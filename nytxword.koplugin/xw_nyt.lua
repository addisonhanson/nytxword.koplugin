--[[
NYT puzzle JSON (svc/crosswords/v6/puzzle/daily/YYYY-MM-DD.json) -> Model.

Takes the already-decoded JSON table, so it works with any JSON library.
Fields used:
  constructors, editor, copyright, publicationDate, notes
  body[1].dimensions.{width,height}
  body[1].cells[]   {} = black square; answer; label; type (1 = plain,
                    anything else = marked, drawn as a circle);
                    moreAnswers.valid = other accepted answers
  body[1].clues[]   label, direction ("Across"/"Down"), text[1].plain,
                    text[1].formatted (HTML, only for clues with italics), cells
                    (0-based cell indexes)
]]

local Model = require("xw_model")

local NYT = {}

-- KOReader's JSON library decodes null as a sentinel function; treat any
-- non-plain value as missing.
local function v(x)
    local t = type(x)
    if t == "string" or t == "number" or t == "boolean" or t == "table" then return x end
    return nil
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }

local function utf8_char(n)
    if n < 0x80 then return string.char(n) end
    if n < 0x800 then return string.char(0xC0 + math.floor(n / 64), 0x80 + n % 64) end
    if n < 0x10000 then
        return string.char(0xE0 + math.floor(n / 4096), 0x80 + math.floor(n / 64) % 64, 0x80 + n % 64)
    end
    return string.char(0xF0 + math.floor(n / 262144), 0x80 + math.floor(n / 4096) % 64,
        0x80 + math.floor(n / 64) % 64, 0x80 + n % 64)
end

local function unescape(s)
    s = s:gsub("&#[xX](%x+);", function(h) return utf8_char(tonumber(h, 16)) end)
    s = s:gsub("&#(%d+);", function(d) return utf8_char(tonumber(d)) end)
    return (s:gsub("&(%a+);", ENTITIES))
end

-- Clue HTML -> plain text, and (only if something is italic) a list of runs
-- { text =, italic = }. Tags other than <i>/<em> are dropped.
function NYT.parse_markup(html)
    local runs, depth, any = {}, 0, false
    local function add(s)
        if s == "" then return end
        local italic = depth > 0
        any = any or italic
        table.insert(runs, { text = unescape(s), italic = italic })
    end
    local pos = 1
    while true do
        local a, b, close, tag = html:find("<(/?)(%a+)[^>]*>", pos)
        add(html:sub(pos, (a or 0) - 1))
        if not a then break end
        tag = tag:lower()
        if tag == "i" or tag == "em" then
            depth = math.max(0, depth + (close == "/" and -1 or 1))
        elseif tag == "br" then
            add(" ")
        end
        pos = b + 1
    end
    local parts = {}
    for _, r in ipairs(runs) do table.insert(parts, r.text) end
    return table.concat(parts), any and runs or nil
end

-- A clue's plain text, and its runs if it has italics. NYT sends "formatted"
-- (HTML) only for clues that need it.
local function clue_text(clue)
    local t = clue.text
    if type(t) == "table" and type(t[1]) == "table" then
        local plain, formatted = t[1].plain, t[1].formatted
        if type(plain) ~= "string" then plain = nil end
        if type(formatted) == "string" then
            local stripped, runs = NYT.parse_markup(formatted)
            return plain or stripped, runs
        end
        return plain or ""
    end
    return type(t) == "string" and t or ""
end

local function notes_text(json)
    local notes = json.notes or (json.body and json.body[1] and json.body[1].notes)
    if type(notes) ~= "table" then return type(notes) == "string" and notes or nil end
    local parts = {}
    for _, n in ipairs(notes) do
        local s = type(n) == "table" and (n.text or n.plain) or n
        if type(s) == "string" and s ~= "" then table.insert(parts, s) end
    end
    return #parts > 0 and table.concat(parts, "\n") or nil
end

-- Returns a Model, or nil and an error message.
function NYT.parse(json)
    local body = type(json) == "table" and json.body and json.body[1]
    if not body or not body.dimensions or not body.cells or not body.clues then
        return nil, "unexpected NYT puzzle format"
    end
    local width, height = body.dimensions.width, body.dimensions.height
    if #body.cells ~= width * height then
        return nil, "cell count does not match grid size"
    end

    local cells = {}
    for i, src in ipairs(body.cells) do
        if type(src) ~= "table" or type(src.answer) ~= "string" then
            cells[i] = { block = true }
        else
            local alts = {}
            local more = type(src.moreAnswers) == "table" and src.moreAnswers.valid
            if type(more) == "table" then
                for _, a in ipairs(more) do
                    if type(a) == "string" then table.insert(alts, a) end
                end
            end
            cells[i] = {
                solution = src.answer:upper(),
                alts = alts,
                number = tonumber(v(src.label)),
                circled = (v(src.type) and src.type ~= 1) or nil,
            }
        end
    end

    local across, down = {}, {}
    for _, clue in ipairs(body.clues) do
        local dir = tostring(v(clue.direction) or ""):lower()
        if dir ~= Model.ACROSS and dir ~= Model.DOWN then
            return nil, "unknown clue direction: " .. tostring(clue.direction)
        end
        local text, runs = clue_text(clue)
        local w = { dir = dir, label = tostring(v(clue.label)), text = text, runs = runs, cells = {} }
        for _, c in ipairs(v(clue.cells) or {}) do
            local ci = c + 1
            if not cells[ci] or cells[ci].block then
                return nil, "clue " .. w.label .. " points at a black square"
            end
            table.insert(w.cells, ci)
        end
        table.insert(dir == Model.ACROSS and across or down, w)
    end
    for _, w in ipairs(down) do table.insert(across, w) end

    local authors = type(json.constructors) == "table" and table.concat(json.constructors, " and ") or nil
    local date = v(json.publicationDate)
    return Model.new{
        width = width, height = height, cells = cells, words = across,
        title = date and ("NY Times " .. date) or "NY Times",
        author = authors, copyright = v(json.copyright),
        notes = notes_text(json), date = date, source = "nyt",
        id = v(json.id) and tostring(json.id),
    }
end

-- Today's date in New York (where NYT dates live), "YYYY-MM-DD", from a Unix
-- time (default now). Uses only the UTC clock, so a Kindle with the wrong
-- time zone still gets it right. US daylight time: second Sunday of March
-- to first Sunday of November (the 2am switch is ignored).
function NYT.today(now)
    now = now or os.time()
    local t = os.date("!*t", now - 5 * 3600)   -- EST
    local function nth_sunday(month, n)
        -- weekday of the 1st (1 = Sunday)
        local first = os.date("!*t", os.time{ year = t.year, month = month, day = 1, hour = 12 }
            + 0).wday
        return 1 + (8 - first) % 7 + 7 * (n - 1)
    end
    local dst = (t.month > 3 and t.month < 11)
        or (t.month == 3 and t.day >= nth_sunday(3, 2))
        or (t.month == 11 and t.day < nth_sunday(11, 1))
    if dst then t = os.date("!*t", now - 4 * 3600) end
    return string.format("%04d-%02d-%02d", t.year, t.month, t.day)
end

-- "YYYY-MM-DD" plus `days`.
function NYT.add_days(date, days)
    local y, mo, d = tostring(date):match("^(%d+)-(%d+)-(%d+)$")
    if not y then return nil end
    local t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d) + days, hour = 12 }
    return os.date("%Y-%m-%d", t)
end

-- Days in a row solved, counting back from `newest` (the latest puzzle out).
-- Puzzles dated today or later don't break the streak while unsolved.
function NYT.streak(newest, today, is_solved)
    local n, date = 0, newest
    while true do
        if is_solved(date) then n = n + 1
        elseif date < today then return n end
        date = NYT.add_days(date, -1)
    end
end

return NYT
