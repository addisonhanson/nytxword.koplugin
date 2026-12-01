--[[
NYT Crossword plugin: menu entries, downloading, puzzle loading and saving.
]]

local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local Net = require("xw_net")
local NYT = require("xw_nyt")
local Puz = require("xw_puz")

local NytXword = WidgetContainer:extend{
    name = "nytxword",
    is_doc_only = false,
}

NytXword.PUZZLE_DIR = DataStorage:getDataDir() .. "/nytxword"

local lfs = require("libs/libkoreader-lfs")
local function lfs_exists(path) return lfs.attributes(path, "mode") == "file" end

-- The Crossword tile in the Kindle library (Crossword.sh) creates this file
-- before starting KOReader; seeing it, we open a puzzle straight away.
NytXword.OPEN_FLAG = NytXword.PUZZLE_DIR .. "/open-on-start"

function NytXword:init()
    self.ui.menu:registerToMainMenu(self)
    require("xw_dev").start(self)
    if lfs.attributes(self.OPEN_FLAG, "mode") == "file" then
        os.remove(self.OPEN_FLAG)
        UIManager:nextTick(function() self:openRecent() end)
    end
end

-- The puzzle last opened, else the newest saved one.
function NytXword:openRecent()
    local last = G_reader_settings:readSetting("nytxword_last")
    if last and lfs.attributes(last, "mode") == "file" then
        return self:openPuzzle(last)
    end
    local names = self:listPuzzles()
    if names[1] then
        return self:openPuzzle(self.PUZZLE_DIR .. "/" .. names[1])
    end
    UIManager:show(InfoMessage:new{
        text = _("No puzzles yet. Use Tools → NYT Crossword → Latest puzzle."),
    })
end

function NytXword:addToMainMenu(menu_items)
    menu_items.nytxword = {
        text = _("NYT Crossword"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = {
                {
                    text = _("Latest puzzle"),
                    callback = function() self:online(function() self:getLatest() end) end,
                },
                {
                    text = _("Pick a date…"),
                    callback = function() self:pickDate() end,
                },
                {
                    text = _("Download last 7 days"),
                    keep_menu_open = true,
                    separator = true,
                    callback = function(touchmenu)
                        self:online(function()
                            self:syncRecent(7)
                            if touchmenu then touchmenu:closeMenu() end
                        end)
                    end,
                },
            }
            local names = self:listPuzzles()
            if #names == 0 then
                table.insert(items, { text = _("No saved puzzles yet"), enabled = false })
            end
            for _, name in ipairs(names) do
                local path = self.PUZZLE_DIR .. "/" .. name
                table.insert(items, {
                    text = self:puzzleLabel(name),
                    callback = function() self:openPuzzle(path) end,
                    hold_callback = function(touchmenu)
                        self:confirmDelete(name, function()
                            if touchmenu then touchmenu:closeMenu() end
                        end)
                    end,
                })
            end
            return items
        end,
    }
end

-- "2026-12-01 Tue  40%" / "2026-12-01 Tue  ✓"
function NytXword:puzzleLabel(name)
    local base = name:gsub("%.json$", ""):gsub("%.puz$", "")
    local y, mo, d = base:match("^(%d+)-(%d+)-(%d+)$")
    if y then
        local t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }
        base = base .. " " .. os.date("%a", t)
    end
    local st = self:readProgress(self.PUZZLE_DIR .. "/" .. name)
    if st and st.solved then
        return base .. "  ✓"
    elseif st and st.total and st.total > 0 and st.filled and st.filled > 0 then
        return string.format("%s  %d%%", base, math.floor(100 * st.filled / st.total))
    end
    return base
end

function NytXword:confirmDelete(name, done)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Delete this puzzle and its progress?") .. "\n" .. name,
        ok_text = _("Delete"),
        ok_callback = function()
            local path = self.PUZZLE_DIR .. "/" .. name
            os.remove(path)
            os.remove(path .. ".progress")
            if done then done() end
        end,
    })
end

-- Downloading ---------------------------------------------------------------

-- Runs fn once Wi-Fi is up (KOReader asks to turn it on if needed).
function NytXword:online(fn)
    NetworkMgr:runWhenOnline(fn)
end

local function iso(t) return os.date("%Y-%m-%d", t) end

local function parse_iso(s)
    local y, mo, d = tostring(s):match("^(%d+)-(%d+)-(%d+)$")
    if not y then return nil end
    return os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }
end

-- Turns a network error into something readable.
local function explain(err, date)
    err = tostring(err)
    if err:match("40[13]") then
        return _("NYT refused the request. The NYT-S token may have expired; replace it in ") .. Net.TOKEN_PATH
    elseif err:match("404") then
        return _("NYT has no puzzle for ") .. tostring(date)
    end
    return err
end

-- Shows a message while fn runs (the UI is blocked meanwhile).
local function with_message(text, fn)
    local msg = InfoMessage:new{ text = text }
    UIManager:show(msg)
    UIManager:forceRePaint()
    local ok, a, b = pcall(fn)
    UIManager:close(msg)
    if not ok then return nil, tostring(a) end
    return a, b
end

-- Downloads one date into PUZZLE_DIR (unless it is already there).
-- Returns the path, or nil and an error message.
function NytXword:download(date)
    local path = self.PUZZLE_DIR .. "/" .. date .. ".json"
    if lfs_exists(path) then return path end
    local token = Net.read_token()
    if not token then
        return nil, _("No NYT token. Put your NYT-S cookie value in ") .. Net.TOKEN_PATH
    end
    local data, err, body = Net.puzzle(date, token)
    if not data then return nil, explain(err, date) end
    local model, perr = NYT.parse(data)
    if not model then return nil, _("Downloaded, but could not read it: ") .. tostring(perr) end
    util.makePath(self.PUZZLE_DIR)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return nil, _("Could not write ") .. path end
    f:write(body)
    f:close()
    os.rename(tmp, path)
    return path
end

function NytXword:getLatest()
    local path, err = with_message(_("Getting the latest puzzle…"), function()
        local date, derr = Net.latest_date()
        if not date then return nil, explain(derr) end
        return self:download(date)
    end)
    if not path then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    self:openPuzzle(path)
end

function NytXword:pickDate()
    local DateTimeWidget = require("ui/widget/datetimewidget")
    local now = os.date("*t")
    UIManager:show(DateTimeWidget:new{
        year = now.year, month = now.month, day = now.day,
        title_text = _("NYT crossword date"),
        ok_text = _("Get puzzle"),
        callback = function(t)
            local date = string.format("%04d-%02d-%02d", t.year, t.month, t.day)
            local path = self.PUZZLE_DIR .. "/" .. date .. ".json"
            if lfs_exists(path) then
                self:openPuzzle(path)
                return
            end
            self:online(function()
                local p, err = with_message(_("Downloading ") .. date .. "…", function()
                    return self:download(date)
                end)
                if not p then
                    UIManager:show(InfoMessage:new{ text = err })
                    return
                end
                self:openPuzzle(p)
            end)
        end,
    })
end

-- Fetch any of the last `days` puzzles that are missing.
function NytXword:syncRecent(days)
    local got, have, failed = 0, 0, {}
    local latest, err = with_message(_("Checking NYT…"), function() return Net.latest_date() end)
    if not latest then
        UIManager:show(InfoMessage:new{ text = explain(err) })
        return
    end
    local t0 = parse_iso(latest)
    for k = 0, days - 1 do
        local date = iso(t0 - k * 86400)
        if lfs_exists(self.PUZZLE_DIR .. "/" .. date .. ".json") then
            have = have + 1
        else
            local p, derr = with_message(
                string.format(_("Downloading %s (%d of %d)…"), date, k + 1, days),
                function() return self:download(date) end)
            if p then got = got + 1 else table.insert(failed, date .. ": " .. tostring(derr)) end
            -- a token problem will fail every date; stop early
            if not p and tostring(derr):match("token") then break end
        end
    end
    local text = string.format(_("Downloaded %d, already had %d."), got, have)
    if #failed > 0 then text = text .. "\n\n" .. table.concat(failed, "\n") end
    UIManager:show(InfoMessage:new{ text = text })
end

-- Puzzle files in PUZZLE_DIR, newest name first.
function NytXword:listPuzzles()
    local names = {}
    if lfs.attributes(self.PUZZLE_DIR, "mode") == "directory" then
        for name in lfs.dir(self.PUZZLE_DIR) do
            if name:match("%.json$") or name:match("%.puz$") then
                table.insert(names, name)
            end
        end
    end
    table.sort(names, function(a, b) return a > b end)
    return names
end

-- Returns a Model or nil, error.
function NytXword:loadPuzzle(path)
    if path:match("%.puz$") then return Puz.load(path) end
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local body = f:read("*a")
    f:close()
    local ok, data = pcall(require("json").decode, body)
    if not ok or type(data) ~= "table" then return nil, "not valid JSON" end
    return NYT.parse(data)
end

-- Progress lives next to the puzzle: <puzzle file>.progress (JSON).
function NytXword:readProgress(path)
    local f = io.open(path .. ".progress", "rb")
    if not f then return nil end
    local body = f:read("*a")
    f:close()
    local ok, data = pcall(require("json").decode, body)
    return ok and type(data) == "table" and data or nil
end

function NytXword:writeProgress(path, model)
    local state = model:get_state()
    local filled, total = 0, 0
    for _, c in ipairs(model.cells) do
        if not c.block then
            total = total + 1
            if c.entry ~= "" then filled = filled + 1 end
        end
    end
    state.filled, state.total = filled, total
    state.solved = filled == total and model:is_solved()
    local ok, body = pcall(require("json").encode, state)
    if not ok then logger.warn("nytxword: could not encode progress", body); return end
    -- write to a temp file, then rename, so a crash never leaves half a file
    local tmp = path .. ".progress.tmp"
    local f = io.open(tmp, "wb")
    if not f then logger.warn("nytxword: could not write", tmp); return end
    f:write(body)
    f:close()
    os.rename(tmp, path .. ".progress")
end

function NytXword:openPuzzle(path)
    local model, err = self:loadPuzzle(path)
    if not model then
        UIManager:show(InfoMessage:new{ text = _("Could not open puzzle: ") .. tostring(err) })
        return
    end
    G_reader_settings:saveSetting("nytxword_last", path)
    local saved = self:readProgress(path)
    if saved then model:set_state(saved) end
    model.settings.jump_after_word = G_reader_settings:isTrue("nytxword_jump_after_word")

    -- Save a moment after the last change, and right away on close/sleep.
    local pending = false
    local function save_now()
        if pending then UIManager:unschedule(self._save_fn) end
        pending = false
        self:writeProgress(path, model)
    end
    self._save_fn = save_now
    local XwScreen = require("xw_screen")
    self.screen = XwScreen:new{
        model = model,
        on_change = function()
            if pending then UIManager:unschedule(save_now) end
            pending = true
            UIManager:scheduleIn(2, save_now)
        end,
        on_save = save_now,
        on_close = function() save_now(); self.screen = nil end,
        on_setting = function(key, value)
            G_reader_settings:saveSetting("nytxword_" .. key, value)
        end,
    }
    UIManager:show(self.screen)
end

-- Hooks for tools/emulator.sh (see xw_dev.lua).
function NytXword:dev_open(name)
    self:openPuzzle(self.PUZZLE_DIR .. "/" .. name)
end

function NytXword:dev_type(text)
    if self.screen then self.screen:refresh(self.screen.model:input(text)) end
end

function NytXword:dev_tab(step)
    if self.screen then self.screen:refresh(self.screen.model:tab(tonumber(step) or 1)) end
end

-- The "Open puzzle" entries as shown in the menu.
function NytXword:dev_list()
    local menu = {}
    self:addToMainMenu(menu)
    local names = {}
    for _, item in ipairs(menu.nytxword.sub_item_table_func()) do
        table.insert(names, item.text)
    end
    return table.concat(names, " | ")
end

function NytXword:dev_sync(days) self:syncRecent(tonumber(days) or 7) end
function NytXword:dev_latest() self:getLatest() end
function NytXword:dev_download(date)
    local p, err = self:download(date)
    return p or ("error: " .. tostring(err))
end

-- Fill every square with its answer except the cursor square; returns the
-- missing answer.
function NytXword:dev_fill_but_one()
    local m = self.screen and self.screen.model
    if not m then return "no puzzle open" end
    for i, c in ipairs(m.cells) do
        if not c.block and i ~= m.cursor.cell then c.entry = c.solution end
    end
    self.screen:refresh({})
    UIManager:setDirty(self.screen, "ui")
    return m.cells[m.cursor.cell].solution
end

-- Replace the current clue's text (to test very long clues).
function NytXword:dev_clue(text)
    if not self.screen then return "no puzzle open" end
    self.screen.model:current_word().text = text or ""
    self.screen.clue_word = nil
    self.screen:refresh({})
end

-- Time a full-screen repaint vs repainting a few squares (ms per call).
function NytXword:dev_bench()
    local sc = self.screen
    if not sc then return "no puzzle open" end
    local Blitbuffer = require("ffi/blitbuffer")
    local Screen = require("device").screen
    local bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(), Screen.bb:getType())
    local time = require("ui/time")
    local n = 30
    local t0 = time.now()
    for _ = 1, n do sc:paintTo(bb, 0, 0) end
    local full = time.to_ms(time.now() - t0) / n
    local w = sc.model:current_word()
    local cells = { w.cells[1], w.cells[2] or w.cells[1], w.cells[3] or w.cells[1] }
    t0 = time.now()
    for _ = 1, n do sc.grid:paint_cells(bb, cells) end
    local few = time.to_ms(time.now() - t0) / n
    bb:free()
    return string.format("full screen %.2f ms, 3 squares %.2f ms", full, few)
end

function NytXword:dev_close()
    if self.screen then self.screen:close() end
end

return NytXword
