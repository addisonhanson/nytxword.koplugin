--[[
NYT Crossword plugin: start-up and menu entry for the home screen (xw_home.lua),
downloading, puzzle loading and saving.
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

local function iso(t) return os.date("%Y-%m-%d", t) end

local function parse_iso(s)
    local y, mo, d = tostring(s):match("^(%d+)-(%d+)-(%d+)$")
    if not y then return nil end
    return os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }
end


-- The Crossword tile in the Kindle library (Crossword.sh) creates this file
-- before starting KOReader; seeing it, we show the Crossword home straight away.
NytXword.OPEN_FLAG = NytXword.PUZZLE_DIR .. "/open-on-start"

local Dispatcher = require("dispatcher")

-- Put "NYT Crossword" at the top of the main (last) menu tab, in the file
-- manager and the reader. The order tables are shared module tables (this is
-- what KOReader's own ui/plugin/insert_menu does for "More tools"); insert
-- only once per run. If the user has a custom menu order for that tab, the
-- entry falls back to its sorting_hint and is appended to the tab instead.
local function add_to_menu_order()
    for _, mod in ipairs{ "ui/elements/filemanager_menu_order", "ui/elements/reader_menu_order" } do
        local ok, order = pcall(require, mod)
        if ok and type(order) == "table" and type(order.main) == "table" then
            local present = false
            for _, id in ipairs(order.main) do
                if id == "nytxword" then present = true; break end
            end
            if not present then
                table.insert(order.main, 1, "nytxword")
                table.insert(order.main, 2, "----------------------------")
            end
        end
    end
end

function NytXword:init()
    add_to_menu_order()
    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    require("xw_dev").start(self)

    -- Show the home screen once per KOReader run: when the Kindle tile asked
    -- for it, or (setting, default on) on startup in the file manager. Plugin
    -- instances are re-created with every FileManager/ReaderUI, so the "once"
    -- flag lives on UIManager, which lasts the whole run.
    local first = not UIManager._nytxword_launched
    UIManager._nytxword_launched = true
    local flag = lfs_exists(self.OPEN_FLAG)
    if flag then os.remove(self.OPEN_FLAG) end
    local in_fm = self.ui.document == nil
    if flag or (first and in_fm and G_reader_settings:nilOrTrue("nytxword_start_home")) then
        UIManager:nextTick(function() self:showHome() end)
    end
end

function NytXword:onDispatcherRegisterActions()
    Dispatcher:registerAction("nytxword_home", {
        category = "none", event = "NytXwordHome",
        title = _("NYT Crossword"), general = true,
    })
end

function NytXword:onNytXwordHome()
    self:showHome()
    return true
end

-- Home screen ---------------------------------------------------------------
-- One home at a time for the whole run (it may outlive the plugin instance
-- that opened it, e.g. when the reader below it closes).

function NytXword:showHome()
    local Home = require("xw_home")
    local cur = UIManager._nytxword_home
    if cur then
        cur.plugin = self
        UIManager:close(cur)
    end
    local home = Home:new{ plugin = self }
    UIManager._nytxword_home = home
    UIManager:show(home)
end

function NytXword:closeHome()
    local home = UIManager._nytxword_home
    if home then
        UIManager._nytxword_home = nil
        UIManager:close(home)
    end
end

-- Leave the home for KOReader's file manager.
function NytXword:goToLibrary()
    self:closeHome()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI.instance then
        ReaderUI.instance:showFileManager()
    end
end

function NytXword:showSettings(home)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local function toggle(key, default)
        local on
        if default then on = G_reader_settings:nilOrTrue(key)
        else on = G_reader_settings:isTrue(key) end
        return (on and "☑ " or "☐ "), function()
            G_reader_settings:saveSetting(key, not on)
            UIManager:close(dialog)
            self:showSettings(home)
        end
    end
    local c1, f1 = toggle("nytxword_start_home", true)
    local c2, f2 = toggle("nytxword_jump_after_word", false)
    local title = _("Crossword settings")
    if not Net.read_token() then
        title = title .. "\n\n" .. _("No NYT token yet: downloads need your NYT-S cookie in ")
            .. Net.TOKEN_PATH
    end
    dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        buttons = {
            { { text = c1 .. _("Open Crossword when KOReader starts"), align = "left", callback = f1 } },
            { { text = c2 .. _("Jump to next clue after a word"), align = "left", callback = f2 } },
            { { text = _("Close"), callback = function() UIManager:close(dialog) end } },
        },
    }
    UIManager:show(dialog)
end

-- The puzzle the home's big card shows: date, and "today", "tomorrow" or
-- "latest". "Today" is the date in New York, from the UTC clock (so the
-- Kindle's time zone does not matter). NYT publishes the next day's puzzle
-- in the evening (10pm ET, 6pm for weekends); the card moves to it once we
-- know it is out: it is downloaded already, or NYT's latest date (noted
-- whenever we were online anyway) says so. Opening the home never goes online.
function NytXword:cardDate()
    local today = NYT.today()
    local tomorrow = NYT.add_days(today, 1)
    local latest = G_reader_settings:readSetting("nytxword_latest")
    if self:findPuzzle(tomorrow) or latest == tomorrow then return tomorrow, "tomorrow" end
    -- A clock that is days behind: trust NYT, call it the latest.
    if type(latest) == "string" and latest > tomorrow then return latest, "latest" end
    return today, "today"
end

-- NYT's latest puzzle date (network); remembered for cardDate.
function NytXword:fetchLatest()
    local date, err = Net.latest_date()
    if date then G_reader_settings:saveSetting("nytxword_latest", date) end
    return date, err
end

-- File name of the saved puzzle for a date, or nil.
function NytXword:findPuzzle(date)
    for _, ext in ipairs{ ".json", ".puz" } do
        if lfs_exists(self.PUZZLE_DIR .. "/" .. date .. ext) then return date .. ext end
    end
end

-- "Name and Name" from a saved NYT puzzle, without decoding the whole file.
function NytXword:puzzleAuthor(path)
    if not path:match("%.json$") then return nil end
    self._authors = self._authors or {}
    local cached = self._authors[path]
    if cached ~= nil then return cached or nil end
    local author = false
    local f = io.open(path, "rb")
    if f then
        local body = f:read("*a")
        f:close()
        local list = body:match('"constructors"%s*:%s*%[(.-)%]')
        if list then
            local names = {}
            for n in list:gmatch('"(.-)"') do table.insert(names, n) end
            if #names > 0 then author = table.concat(names, ", ") end
        end
    end
    self._authors[path] = author
    return author or nil
end

function NytXword:addToMainMenu(menu_items)
    menu_items.nytxword = {
        text = _("NYT Crossword"),
        sorting_hint = "main",
        callback = function() self:showHome() end,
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

-- "2026-12-01.json" -> "Tuesday, December 1, 2026"
function NytXword:puzzleTitle(name)
    local t = parse_iso(name:match("^(%d+%-%d+%-%d+)"))
    if not t then return name end
    return os.date("%A, %B ", t) .. tonumber(os.date("%d", t)) .. os.date(", %Y", t)
end

function NytXword:confirmDelete(name, done)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Delete this puzzle and its progress?") .. "\n\n" .. self:puzzleTitle(name),
        ok_text = _("Delete"),
        ok_callback = function()
            local path = self.PUZZLE_DIR .. "/" .. name
            -- a deleted puzzle still counts for the streak
            local date = name:match("^(%d+%-%d+%-%d+)%.%w+$")
            if date and self:isSolved(date) then
                local kept = G_reader_settings:readSetting("nytxword_solved", {})
                kept[date] = true
                G_reader_settings:saveSetting("nytxword_solved", kept)
            end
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
        local date, derr = self:fetchLatest()
        if not date then return nil, explain(derr) end
        return self:download(date)
    end)
    if not path then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    self:openPuzzle(path)
end

-- Card tap: open the card's puzzle (see cardDate), downloading it first if
-- needed. While online, also note NYT's latest date, so the card can move
-- on to tomorrow's puzzle when it is out. If NYT has nothing for the date
-- (a wrong clock), get its latest instead.
function NytXword:openToday(home)
    local back = home and function() home:rebuild() end
    local date = self:cardDate()
    local name = self:findPuzzle(date)
    if name then return self:openPuzzle(self.PUZZLE_DIR .. "/" .. name, back) end
    self:online(function()
        local path, err = with_message(_("Downloading the puzzle…"), function()
            local p, derr = self:download(date)
            local latest, lerr = self:fetchLatest()
            if p or not tostring(derr):match("NYT has no puzzle") then return p, derr end
            if not latest then return nil, explain(lerr) end
            return self:download(latest)
        end)
        if back then back() end
        if not path then
            UIManager:show(InfoMessage:new{ text = err })
            return
        end
        self:openPuzzle(path, back)
    end)
end

-- Leave KOReader for the Kindle's own home screen, the way Menu > Exit does:
-- the file manager (or reader) closes, saving its settings, and KOReader
-- quits once nothing is left on screen. Puzzle progress is saved first.
function NytXword:exitKOReader()
    if self.screen then self.screen:close() end
    self:closeHome()
    G_reader_settings:flush()
    UIManager:broadcastEvent(require("ui/event"):new("Exit"))
end

-- "Pick a date": a month calendar (xw_calendar.lua), opening on the month of
-- the home card's date. back: called when the opened puzzle closes (the home
-- refreshes itself). ym: "YYYY-MM" to show instead (dev hook).
function NytXword:pickDate(back, ym)
    local card = self:cardDate()
    local y, m = tostring(ym or card):match("^(%d+)-(%d+)")
    local Calendar = require("xw_calendar")
    -- days after the card's date can't be picked (unless already saved)
    UIManager:show(Calendar:new{
        plugin = self,
        year = tonumber(y), month = tonumber(m),
        max_date = card, mark_date = card,
        on_pick = function(date) self:openDate(date, back) end,
    })
end

-- Open the puzzle for a date, downloading it first if needed.
function NytXword:openDate(date, back)
    local name = self:findPuzzle(date)
    if name then return self:openPuzzle(self.PUZZLE_DIR .. "/" .. name, back) end
    self:online(function()
        local p, err = with_message(_("Downloading ") .. date .. "…", function()
            return self:download(date)
        end)
        if not p then
            UIManager:show(InfoMessage:new{ text = err })
            return
        end
        self:openPuzzle(p, back)
    end)
end

-- Fetch any of the last `days` puzzles that are missing; done() afterwards.
function NytXword:syncRecent(days, done)
    local got, have, failed = 0, 0, {}
    local latest, err = with_message(_("Checking NYT…"), function() return self:fetchLatest() end)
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
    if done then done() end
    UIManager:show(InfoMessage:new{ text = text, timeout = #failed == 0 and 3 or nil })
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

-- Was the puzzle of this date solved? Looks for the flag in the progress file
-- without decoding it, as a long streak checks many files.
function NytXword:isSolved(date)
    local kept = G_reader_settings:readSetting("nytxword_solved")
    if kept and kept[date] then return true end
    local name = self:findPuzzle(date)
    local f = name and io.open(self.PUZZLE_DIR .. "/" .. name .. ".progress", "rb")
    if not f then return false end
    local body = f:read("*a")
    f:close()
    return body:find('"solved"%s*:%s*true') ~= nil
end

-- Number of daily puzzles in a row solved (see NYT.streak).
function NytXword:streak()
    return NYT.streak(self:cardDate(), NYT.today(), function(d) return self:isSolved(d) end)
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

-- back (optional): called after the puzzle closes, e.g. to refresh the home.
function NytXword:openPuzzle(path, back)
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
        on_close = function()
            save_now()
            self.screen = nil
            if back then back() end
        end,
        on_home = function()
            -- the close above already refreshes a home opened from (back)
            local home = UIManager._nytxword_home
            if not home then self:showHome() elseif not back then home:rebuild() end
        end,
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
    if self.screen then self.screen:refresh(self.screen.model:step_word(tonumber(step) or 1)) end
end

-- The home screen's puzzle rows: "name state" for the Today card and the
-- current page of the list.
function NytXword:dev_list()
    local home = UIManager._nytxword_home
    if not home then return "home not shown" end
    local out = { home.card_kind .. " " .. home.card_date .. " " .. tostring(home.card_name) }
    local first = (home.page - 1) * home.per_page + 1
    for k = first, math.min(#home.names, first + home.per_page - 1) do
        local st = self:readProgress(self.PUZZLE_DIR .. "/" .. home.names[k]) or {}
        table.insert(out, string.format("%s %s/%s%s", home.names[k], tostring(st.filled),
            tostring(st.total), st.solved and " solved" or ""))
    end
    return table.concat(out, " | ") .. string.format(" (page %d/%d)", home.page, home.pages)
end

function NytXword:dev_home() self:showHome() end
function NytXword:dev_home_close() self:closeHome() end
function NytXword:dev_page(step)
    local home = UIManager._nytxword_home
    if home then home:turnPage(tonumber(step) or 1) end
end
-- "YYYY-MM": show the calendar on that month (default: the card's month).
function NytXword:dev_calendar(ym)
    local home = UIManager._nytxword_home
    self:pickDate(home and function() home:rebuild() end, ym)
end
function NytXword:dev_calendar_close()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.on_pick then return w.widget:close() end
    end
end
function NytXword:dev_settings() self:showSettings(UIManager._nytxword_home) end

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

-- Replace the current clue's text, which may have <i> (to test clue layout).
function NytXword:dev_clue(text)
    if not self.screen then return "no puzzle open" end
    local w = self.screen.model:current_word()
    w.text, w.runs = NYT.parse_markup(text or "")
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

-- Draw over the top corners of the screen, as the Kindle's status bar does.
function NytXword:dev_bleed()
    local Blitbuffer = require("ffi/blitbuffer")
    local bb = require("device").screen.bb
    bb:paintRect(8, 6, 70, 22, Blitbuffer.COLOR_DARK_GRAY)
    bb:paintRect(bb:getWidth() - 78, 6, 70, 22, Blitbuffer.COLOR_DARK_GRAY)
end

-- Sleep and wake the way KOReader does on a Kindle with ads.
function NytXword:dev_sleep(wake)
    require("device").screen_saver_mode = not wake
    UIManager:broadcastEvent(require("ui/event"):new(wake and "Resume" or "Suspend"))
end

-- Check the top of the grid now: the region repaired, and the time it took.
function NytXword:dev_repair()
    if not self.screen then return "no puzzle open" end
    local time = require("ui/time")
    local t0 = time.now()
    local region = self.screen:repairTop()
    return string.format("%s, %.1f ms", region and tostring(region) or "clean",
        time.to_ms(time.now() - t0))
end

function NytXword:dev_clues()
    if self.screen then self.screen:showClues() end
end

function NytXword:dev_close()
    if self.screen then self.screen:close() end
end

return NytXword
