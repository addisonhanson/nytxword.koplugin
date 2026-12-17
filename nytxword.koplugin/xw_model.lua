--[[
Puzzle model: grid, words, cursor, entry, check/reveal and saved state.
No KOReader dependencies, so it can be tested with plain LuaJIT.

Cells are indexed 1..width*height, row-major. A cell is either
  { block = true }
or
  { solution = "A" | "HEART",   -- one or more letters (rebus)
    alts     = { "H", ... },     -- other accepted answers (may be empty)
    number   = 12 | nil,         -- label shown in the corner
    circled  = true | nil,
    entry    = "",               -- what the player typed ("" = empty)
    revealed = true | nil,       -- filled by Reveal; locked
    wrong    = true | nil,       -- marked by Check; cleared on edit
  }

A word is { dir = "across"|"down", label = "12", text = "clue", cells = {i,...} },
plus runs = { { text =, italic = }, ... } when the clue has italics.
Words come from the source (NYT gives each clue's cells) or from
Model.number_grid for formats that only give a grid (.puz).
]]

local Model = {}
Model.__index = Model

local ACROSS, DOWN = "across", "down"
Model.ACROSS, Model.DOWN = ACROSS, DOWN

local function other(dir) return dir == ACROSS and DOWN or ACROSS end

-- Standard crossword numbering. Fills cell.number and returns a list of
-- words (without clue text) in clue order: all across words, then all down.
function Model.number_grid(width, height, cells)
    local function open(r, c)
        return r >= 1 and r <= height and c >= 1 and c <= width
            and not cells[(r - 1) * width + c].block
    end
    local across, down, n = {}, {}, 0
    for r = 1, height do
        for c = 1, width do
            if open(r, c) then
                local starts_a = not open(r, c - 1) and open(r, c + 1)
                local starts_d = not open(r - 1, c) and open(r + 1, c)
                if starts_a or starts_d then
                    n = n + 1
                    cells[(r - 1) * width + c].number = n
                end
                if starts_a then
                    local w = { dir = ACROSS, label = tostring(n), cells = {} }
                    local cc = c
                    while open(r, cc) do
                        table.insert(w.cells, (r - 1) * width + cc); cc = cc + 1
                    end
                    table.insert(across, w)
                end
                if starts_d then
                    local w = { dir = DOWN, label = tostring(n), cells = {} }
                    local rr = r
                    while open(rr, c) do
                        table.insert(w.cells, (rr - 1) * width + c); rr = rr + 1
                    end
                    table.insert(down, w)
                end
            end
        end
    end
    for _, w in ipairs(down) do table.insert(across, w) end
    return across
end

--[[ Build a model.
args: width, height, cells, words, and optional meta fields
(title, author, copyright, notes, date, source, id). ]]
function Model.new(args)
    local self = setmetatable({}, Model)
    self.width, self.height = args.width, args.height
    self.cells = args.cells
    self.words = args.words
    self.meta = {
        title = args.title, author = args.author, copyright = args.copyright,
        notes = args.notes, date = args.date, source = args.source, id = args.id,
    }
    self.settings = { jump_after_word = false }
    for _, cell in ipairs(self.cells) do
        if not cell.block then
            cell.entry = cell.entry or ""
            cell.alts = cell.alts or {}
        end
    end
    -- cell index -> { across = word, down = word, across_pos = k, down_pos = k }
    self.cell_words = {}
    for wi, w in ipairs(self.words) do
        w.index = wi
        for k, ci in ipairs(w.cells) do
            local cw = self.cell_words[ci] or {}
            self.cell_words[ci] = cw
            cw[w.dir] = w
            cw[w.dir .. "_pos"] = k
        end
    end
    -- Cursor starts on the first word.
    local first = self.words[1]
    self.cursor = { cell = first and first.cells[1] or 1, dir = first and first.dir or ACROSS }
    return self
end

-- Grid helpers ---------------------------------------------------------------

function Model:rc(i) return math.floor((i - 1) / self.width) + 1, (i - 1) % self.width + 1 end
function Model:index(r, c) return (r - 1) * self.width + c end
function Model:cell(i) return self.cells[i] end

function Model:word_at(i, dir)
    local cw = self.cell_words[i]
    return cw and cw[dir]
end

function Model:current_word()
    return self:word_at(self.cursor.cell, self.cursor.dir)
end

local function is_empty(cell) return cell.entry == "" end

function Model:word_filled(w)
    for _, ci in ipairs(w.cells) do
        if is_empty(self.cells[ci]) then return false end
    end
    return true
end

function Model:first_empty(w)
    for _, ci in ipairs(w.cells) do
        if is_empty(self.cells[ci]) then return ci end
    end
end

function Model:is_complete()
    for _, cell in ipairs(self.cells) do
        if not cell.block and is_empty(cell) then return false end
    end
    return true
end

-- Accepted answers for a cell, upper-case.
local function accepts(cell, entry)
    entry = entry:upper()
    if entry == cell.solution:upper() then return true end
    for _, a in ipairs(cell.alts) do
        if entry == a:upper() then return true end
    end
    return false
end
Model.accepts = accepts

function Model:is_solved()
    for _, cell in ipairs(self.cells) do
        if not cell.block and not accepts(cell, cell.entry) then return false end
    end
    return true
end

-- Navigation -----------------------------------------------------------------
-- Every mutating call returns a list of cell indexes whose appearance may
-- have changed, so the UI can redraw only those.

local function word_cells_set(w, set)
    if w then for _, ci in ipairs(w.cells) do set[ci] = true end end
end

-- Cells that are highlighted because of the cursor (current word).
function Model:highlight_set()
    local set = {}
    word_cells_set(self:current_word(), set)
    set[self.cursor.cell] = true
    return set
end

-- Moves the cursor; returns the union of old and new highlighted cells.
function Model:_move(cell, dir)
    local before = self:highlight_set()
    self.cursor.cell, self.cursor.dir = cell, dir
    for ci in pairs(self:highlight_set()) do before[ci] = true end
    return before
end

local function set_to_list(set)
    local list = {}
    for ci in pairs(set) do table.insert(list, ci) end
    table.sort(list)
    return list
end

--[[ Tap on a cell (NYT app rules). Tapping the cursor square switches
direction (if it has a word that way); tapping any other square moves the
cursor there and keeps the direction when possible. ]]
function Model:tap(i)
    local cell = self.cells[i]
    if not cell or cell.block then return {} end
    local dir = self.cursor.dir
    if i == self.cursor.cell then
        if self:word_at(i, other(dir)) then dir = other(dir) end
    elseif not self:word_at(i, dir) then
        dir = other(dir)
    end
    return set_to_list(self:_move(i, dir))
end

-- Position of the cursor cell within its word.
function Model:_pos()
    local cw = self.cell_words[self.cursor.cell]
    return cw and cw[self.cursor.dir .. "_pos"]
end

-- Next word in clue order (across list, then down list, wrapping),
-- preferring words with empty cells. step = 1 or -1.
function Model:_next_word(from, step, same_dir_only)
    local n = #self.words
    local any_empty = not self:is_complete()
    local i = from.index
    for _ = 1, n do
        i = (i - 1 + step) % n + 1
        local w = self.words[i]
        if (not same_dir_only or w.dir == from.dir)
            and (not any_empty or not self:word_filled(w)) then
            return w
        end
    end
    return from
end

function Model:_goto_word(w)
    local target = self:first_empty(w) or w.cells[1]
    return self:_move(target, w.dir)
end

-- Jump to a word (from the clue list): its first empty square, or its start.
function Model:jump_to_word(w)
    return set_to_list(self:_goto_word(w))
end

-- Clue-bar arrows: the next (step=1) or previous (step=-1) clue in the same
-- direction that has empty squares, wrapping around. Once every clue in this
-- direction is filled, steps through them one by one (to review answers).
function Model:step_word(step)
    local w = self:current_word()
    if not w then return {} end
    local same = {}
    for _, x in ipairs(self.words) do
        if x.dir == w.dir then table.insert(same, x) end
    end
    for k, x in ipairs(same) do
        if x == w then
            local target
            for n = 1, #same do  -- n = #same is the current word itself
                local c = same[(k - 1 + n * step) % #same + 1]
                if not self:word_filled(c) then target = c; break end
            end
            target = target or same[(k - 1 + step) % #same + 1]
            return set_to_list(self:_goto_word(target))
        end
    end
    return {}
end

-- Tab: next (step=1) or previous (step=-1) clue with empty squares.
function Model:tab(step)
    local w = self:current_word()
    if not w then return {} end
    return set_to_list(self:_goto_word(self:_next_word(w, step or 1, false)))
end

--[[ Type into the cursor cell. text is one letter, or several for a rebus.
After typing:
  - if the word still has empty squares, go to the next empty one after
    this square (wrapping within the word);
  - if this keystroke filled the word, stay (or, with jump_after_word, go to
    the next word in the same direction that has empty squares);
  - if the word was already full, step to the next square in the word. ]]
function Model:input(text)
    local i = self.cursor.cell
    local cell = self.cells[i]
    local changed = {}
    local w = self:current_word()
    local was_full = w and self:word_filled(w)
    if not cell.revealed then
        cell.entry = text:upper()
        cell.wrong = nil
    end
    changed[i] = true
    if w then
        local pos = self:_pos()
        local target
        if not self:word_filled(w) then
            local n = #w.cells
            for k = 1, n - 1 do
                local ci = w.cells[(pos - 1 + k) % n + 1]
                if is_empty(self.cells[ci]) then target = ci; break end
            end
        elseif was_full then
            target = w.cells[pos + 1]
        elseif self.settings.jump_after_word then
            local nw = self:_next_word(w, 1, true)
            if nw ~= w then
                for ci in pairs(self:_goto_word(nw)) do changed[ci] = true end
            end
        end
        if target then
            for ci in pairs(self:_move(target, self.cursor.dir)) do changed[ci] = true end
        end
    end
    return set_to_list(changed)
end

-- Set the cursor square's text without moving (used while typing a rebus).
function Model:set_entry(text)
    local i = self.cursor.cell
    local cell = self.cells[i]
    if cell.revealed then return {} end
    cell.entry, cell.wrong = text:upper(), nil
    return { i }
end

-- Backspace: clear this square, or if it is empty, step back and clear that.
function Model:backspace()
    local i = self.cursor.cell
    local cell = self.cells[i]
    local changed = {}
    if not is_empty(cell) and not cell.revealed then
        cell.entry, cell.wrong = "", nil
        changed[i] = true
    else
        local w = self:current_word()
        local pos = self:_pos()
        if w and pos and pos > 1 then
            local prev = w.cells[pos - 1]
            local pc = self.cells[prev]
            if not pc.revealed then pc.entry, pc.wrong = "", nil end
            for ci in pairs(self:_move(prev, self.cursor.dir)) do changed[ci] = true end
        end
    end
    return set_to_list(changed)
end

-- Check and reveal ------------------------------------------------------------

function Model:_scope_cells(scope)
    if scope == "cell" then return { self.cursor.cell } end
    if scope == "word" then
        local w = self:current_word()
        return w and w.cells or { self.cursor.cell }
    end
    local all = {}
    for i, cell in ipairs(self.cells) do
        if not cell.block then table.insert(all, i) end
    end
    return all
end

-- Marks wrong (non-empty, incorrect) squares. Returns changed cells and the
-- number of wrong squares.
function Model:check(scope)
    local changed, wrong = {}, 0
    for _, i in ipairs(self:_scope_cells(scope)) do
        local cell = self.cells[i]
        if not is_empty(cell) and not accepts(cell, cell.entry) then
            cell.wrong = true
            wrong = wrong + 1
            table.insert(changed, i)
        end
    end
    return changed, wrong
end

function Model:reveal(scope)
    local changed = {}
    for _, i in ipairs(self:_scope_cells(scope)) do
        local cell = self.cells[i]
        if not accepts(cell, cell.entry) then
            cell.entry = cell.solution:upper()
            cell.revealed = true
            cell.wrong = nil
            table.insert(changed, i)
        end
    end
    return changed
end

-- Saved state -------------------------------------------------------------------
-- Plain tables only, so the caller can store them as JSON or LuaSettings.

function Model:get_state()
    local entries, revealed, wrong = {}, {}, {}
    for i, cell in ipairs(self.cells) do
        if not cell.block then
            if cell.entry ~= "" then entries[tostring(i)] = cell.entry end
            if cell.revealed then table.insert(revealed, i) end
            if cell.wrong then table.insert(wrong, i) end
        end
    end
    return {
        version = 1,
        entries = entries, revealed = revealed, wrong = wrong,
        cursor = { cell = self.cursor.cell, dir = self.cursor.dir },
    }
end

function Model:set_state(state)
    if type(state) ~= "table" or state.version ~= 1 then return false end
    for i, entry in pairs(state.entries or {}) do
        local cell = self.cells[tonumber(i)]
        if cell and not cell.block and type(entry) == "string" then
            cell.entry = entry
        end
    end
    for _, i in ipairs(state.revealed or {}) do
        local cell = self.cells[i]
        if cell and not cell.block then cell.revealed = true end
    end
    for _, i in ipairs(state.wrong or {}) do
        local cell = self.cells[i]
        if cell and not cell.block then cell.wrong = true end
    end
    local cur = state.cursor
    if cur and self.cells[cur.cell] and not self.cells[cur.cell].block
        and self:word_at(cur.cell, cur.dir) then
        self.cursor.cell, self.cursor.dir = cur.cell, cur.dir
    end
    return true
end

return Model
