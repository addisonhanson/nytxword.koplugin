--[[
Full-screen solving view: grid on top, current clue under it, keyboard at
the bottom. Menu key (left of Z): rebus, clue list, check, reveal, settings,
close. Rebus mode: type several letters into the current square, then Done
(the menu key, relabelled).

Refresh strategy: every model action returns the squares it changed; only
their bounding box (and the clue bar, if the clue changed) is refreshed with
a partial "ui" update, so typing does not flash the whole screen.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local Device = require("device")
local Screen = Device.screen
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local WidgetContainer = require("ui/widget/container/widgetcontainer")

local GridWidget = require("xw_grid")
local Keyboard = require("xw_keyboard")
local RichText = require("xw_richtext")
local ClueList = require("xw_cluelist")

local CLUE_BG = Blitbuffer.COLOR_GRAY_E

local function size_px(px)
    local scale = Screen:scaleBySize(1000) / 1000
    return math.max(6, math.floor(px / scale + 0.5))
end
local function face_px(name, px) return Font:getFace(name, size_px(px)) end

local XwScreen = InputContainer:extend{
    model = nil,
    on_close = nil,       -- called after the screen closes
    on_home = nil,        -- "Crossword home" menu entry (after closing)
    covers_fullscreen = true,
}

function XwScreen:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    -- On a 600x800 screen: grid with at least a 4px margin at the sides and
    -- top (38px squares on 15x15, so 15px at the sides), clue bar 50px,
    -- keyboard (3 rows) at least 170px, taking whatever the grid leaves.
    self.clue_h = math.floor(sh * 0.0625)
    local kb_min = math.floor(sh * 0.2125)
    self.grid = GridWidget:new{ model = self.model, width = sw,
        height = sh - self.clue_h - kb_min, pad = math.floor(sw / 150) }
    self.kb_h = sh - self.grid.dimen.h - self.clue_h
    self.clue_px = 19
    self.clue_face = face_px("cfont", self.clue_px)
    self.clue_bold = face_px("smallinfofontbold", self.clue_px)
    self.arrow_w = math.floor(sw * 0.08)  -- 48px tap zone at each end
    self.chevron_size = 18

    self.clue_slot = WidgetContainer:new{ dimen = Geom:new{ w = sw, h = self.clue_h } }
    self.keyboard = Keyboard:new{ width = sw, height = self.kb_h }
    -- Known positions up front, so taps work even before the first paint.
    self.grid.dimen.x, self.grid.dimen.y = 0, 0
    self.keyboard.dimen.x, self.keyboard.dimen.y = 0, sh - self.kb_h
    self:_update_clue()
    -- No message on opening an already full puzzle; only on changes.
    self.last_status = self:_status()

    self[1] = FrameContainer:new{
        width = sw, height = sh, padding = 0, bordersize = 0, margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{ align = "left", self.grid, self.clue_slot, self.keyboard },
    }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = self.dimen } },
        Hold = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
end

-- A chevron ("<" or ">") drawn with rectangles, centred in its box.
local Chevron = WidgetContainer:extend{ dir = 1, size = 10, thick = 3 }

function Chevron:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local cx = x + math.floor(self.dimen.w / 2)
    local cy = y + math.floor(self.dimen.h / 2)
    local half = math.floor(self.size / 2)
    for k = -half, half do
        -- dir 1 = ">", -1 = "<"; the tip sits at the centre line
        local dx = (half - math.abs(k)) * self.dir - math.floor(self.dir * half / 2)
        bb:paintRect(cx + dx - math.floor(self.thick / 2), cy + k, self.thick, 1,
            Blitbuffer.COLOR_BLACK)
    end
end

-- Rebuilds the clue bar for the current word, on a light gray bar:
--   <  12A        clue, centred        >
-- The arrows step to the previous/next unfilled clue (Across, then Down).
-- Every clue is shown in full: the font shrinks (one line, then two) down to
-- a minimum size; beyond that the bar gets more lines and grows upward over
-- the bottom of the grid while that clue is selected.
function XwScreen:_update_clue()
    local w = self.model:current_word()
    local label = w and (w.label .. (w.dir == "across" and "A" or "D")) or ""
    local text = w and w.text or ""
    local gap = 10
    local arrow_w = self.arrow_w
    local label_widget = TextWidget:new{ text = label, face = self.clue_bold }
    -- Fixed label column (widest label), so the clue area never shifts.
    local label_col = TextWidget:new{ text = "000D", face = self.clue_bold }:getSize().w
    local max_w = self.dimen.w - 2 * arrow_w - label_col - gap
    local base_h = self.clue_h - 2
    local MIN_PX = 13

    -- The clue wrapped to the bar's width; RichText if it has italics.
    local runs = w and w.runs
    local function wrapped(px)
        if runs then
            return RichText:new{ runs = runs, font_size = size_px(px), width = max_w,
                align = "center" }
        end
        return TextBoxWidget:new{
            text = text, face = face_px("cfont", px), width = max_w,
            alignment = "center", bgcolor = CLUE_BG,
        }
    end

    local box
    -- 1. One line, shrinking.
    for px = self.clue_px, MIN_PX, -1 do
        local t = runs and wrapped(px) or TextWidget:new{ text = text, face = face_px("cfont", px) }
        local fits
        if runs then fits = #t.lines <= 1 and (not t.lines[1] or t.lines[1].w <= max_w)
        else fits = t:getSize().w <= max_w end
        if fits then box = t; break end
        t:free()
    end
    -- 2. Two lines in the normal bar, shrinking.
    if not box then
        for px = self.clue_px, MIN_PX, -1 do
            local t = wrapped(px)
            if t:getSize().h <= base_h then box = t; break end
            t:free()
        end
    end
    -- 3. As many lines as it takes, at the minimum size.
    if not box then box = wrapped(MIN_PX) end
    local bar_h = math.max(self.clue_h, box:getSize().h + 8)

    self.clue_word = w
    self.bar_h = bar_h
    self.clue_bar = FrameContainer:new{
        width = self.dimen.w, height = bar_h,
        padding = 0, bordersize = 0, margin = 0,
        background = CLUE_BG,
        HorizontalGroup:new{
            align = "center",
            Chevron:new{ dimen = Geom:new{ w = arrow_w, h = bar_h }, dir = -1,
                size = self.chevron_size, thick = 3 },
            LeftContainer:new{
                dimen = Geom:new{ w = label_col, h = bar_h },
                label_widget,
            },
            HorizontalSpan:new{ width = gap },
            CenterContainer:new{
                dimen = Geom:new{ w = max_w, h = bar_h },
                box,
            },
            Chevron:new{ dimen = Geom:new{ w = arrow_w, h = bar_h }, dir = 1,
                size = self.chevron_size, thick = 3 },
        },
    }
end

-- Top of the clue bar on screen (it may reach up over the grid).
function XwScreen:_bar_top()
    return self.grid.dimen.h + self.clue_h - self.bar_h
end

-- The bar is painted last, on top, so a tall bar can cover the grid's bottom.
function XwScreen:paintTo(bb, x, y)
    InputContainer.paintTo(self, bb, x, y)
    self.clue_bar:paintTo(bb, x, y + self:_bar_top())
end

-- Refresh the squares in `changed`, plus the clue bar if the word changed.
-- Fast path: paint just those squares (and the bar) straight into the screen
-- buffer and refresh only their area, so typing doesn't repaint the whole
-- screen. Falls back to a full repaint when something covers this screen
-- (a dialog) or a tall clue bar overlaps the grid where things changed.
function XwScreen:refresh(changed)
    changed = changed or {}
    if self.on_change then self.on_change() end
    local word_changed = self.model:current_word() ~= self.clue_word
    local old_top = self:_bar_top()
    if word_changed then self:_update_clue() end
    local new_top = self:_bar_top()

    local direct = UIManager:getTopmostVisibleWidget() == self and old_top == new_top
    if direct and new_top < self.grid.dimen.h then
        for _, i in ipairs(changed) do
            local _, cy, _, ch = self.grid:cell_rect(i)
            if self.grid.dimen.y + cy + ch > new_top then direct = false; break end
        end
    end

    if direct then
        if #changed > 0 then
            self.grid:paint_cells(Screen.bb, changed)
            local region = self.grid:region_for(changed)
            UIManager:setDirty(nil, function() return "ui", region end)
        end
        if word_changed then
            self.clue_bar:paintTo(Screen.bb, 0, new_top)
            local bar = Geom:new{ x = 0, y = new_top, w = self.dimen.w, h = self.bar_h }
            UIManager:setDirty(nil, function() return "ui", bar end)
        end
        return
    end

    local region = self.grid:region_for(changed)
    if region then
        UIManager:setDirty(self, function() return "ui", region end)
    end
    if word_changed then
        -- cover both the old and new bar (a tall bar may have hidden grid rows)
        local top = math.min(old_top, new_top)
        local clue_region = Geom:new{ x = 0, y = top, w = self.dimen.w,
            h = self.grid.dimen.h + self.clue_h - top }
        UIManager:setDirty(self, function() return "ui", clue_region end)
    end
end

function XwScreen:onTap(_, ges)
    local p = ges.pos
    if p.y < self:_bar_top() then
        local i = self.grid:cell_at(p.x, p.y)
        if i then
            if self.rebus then self:finishRebus() end
            self:refresh(self.model:tap(i))
        end
        return true
    end
    if p.y >= self.dimen.h - self.kb_h then
        local key = self.keyboard:key_at(p.x, p.y)
        if key then self:press(key) end
    else
        -- Clue bar: arrows at the edges step through the unfilled clues,
        -- Across then Down; the middle switches Across/Down, like tapping the
        -- cursor square.
        if self.rebus then self:finishRebus() end
        if p.x < self.arrow_w then
            self:refresh(self.model:step_word(-1))
        elseif p.x >= self.dimen.w - self.arrow_w then
            self:refresh(self.model:step_word(1))
        else
            self:refresh(self.model:tap(self.model.cursor.cell))
        end
    end
    return true
end

function XwScreen:showClues()
    if self.rebus then self:finishRebus() end
    ClueList.show(self.model, function(w)
        self:refresh(self.model:jump_to_word(w))
    end)
end

function XwScreen:onHold()
    return true
end

function XwScreen:press(key)
    local m = self.model
    if self.rebus then
        if #key == 1 then
            self.rebus = self.rebus .. key
            self:refresh(m:set_entry(self.rebus))
        elseif key == "backspace" then
            self.rebus = self.rebus:sub(1, -2)
            self:refresh(m:set_entry(self.rebus))
        elseif key == "menu" then -- labelled "Done" while typing a rebus
            self:finishRebus()
        end
        return
    end
    if #key == 1 then
        self:refresh(m:input(key))
        self:checkSolved()
    elseif key == "backspace" then
        self:refresh(m:backspace())
        self:checkSolved() -- silent; just notes the grid is no longer full
    elseif key == "menu" then
        self:showMenu()
    end
end

-- Rebus mode (from the menu): letters build up in the cursor square without
-- moving; Done (the menu key, relabelled) or a tap on the grid enters them
-- like a single letter.
function XwScreen:startRebus()
    self.rebus = self.model:cell(self.model.cursor.cell).entry
    local region = self.keyboard:set_label("menu", "Done")
    UIManager:setDirty(self, function() return "ui", region end)
end

function XwScreen:finishRebus()
    local text = self.rebus
    self.rebus = nil
    local region = self.keyboard:set_label("menu", "")
    UIManager:setDirty(self, function() return "ui", region end)
    if text == "" then
        self:refresh(self.model:set_entry(""))
    else
        self:refresh(self.model:input(text))
        self:checkSolved()
    end
end

-- "2026-12-01" -> "Tuesday, December 1, 2026"
local function nice_date(iso)
    local y, mo, d = tostring(iso or ""):match("^(%d+)-(%d+)-(%d+)$")
    if not y then return nil end
    local t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }
    return os.date("%A, %B ", t) .. tonumber(d) .. os.date(", %Y", t)
end

-- A simple one-column menu. Check and Reveal open a second short list.
function XwScreen:showMenu()
    local m = self.model
    local function list(title, rows)
        local dialog
        local buttons = {}
        for _, r in ipairs(rows) do
            table.insert(buttons, { {
                text = r[1], align = "left",
                callback = function()
                    UIManager:close(dialog)
                    r[2]()
                end,
            } })
        end
        dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = buttons }
        UIManager:show(dialog)
    end

    local function check(scope)
        local changed, wrong = m:check(scope)
        self:refresh(changed)
        UIManager:show(InfoMessage:new{
            text = wrong == 0 and "No mistakes." or
                (wrong == 1 and "1 square is wrong." or wrong .. " squares are wrong."),
            timeout = 2,
        })
    end
    local function reveal(scope)
        self:refresh(m:reveal(scope))
        self:checkSolved()
    end

    local title = nice_date(m.meta.date) or m.meta.title or "Crossword"
    if m.meta.author then title = title .. "\n" .. m.meta.author end
    local jump = m.settings.jump_after_word
    local rows = {}
    if self.on_home then
        table.insert(rows, { "Crossword home", function()
            self:close()
            self.on_home()
        end })
    end
    for _, r in ipairs{
        { "Rebus", function() self:startRebus() end },
        { "Clue list", function() self:showClues() end },
        { "Check…", function()
            list("Check", {
                { "Square", function() check("cell") end },
                { "Word", function() check("word") end },
                { "Puzzle", function() check("puzzle") end },
            })
        end },
        { "Reveal…", function()
            list("Reveal", {
                { "Square", function() reveal("cell") end },
                { "Word", function() reveal("word") end },
                { "Whole puzzle", function()
                    list("Reveal the whole puzzle?", {
                        { "Yes, reveal it", function() reveal("puzzle") end },
                        { "Cancel", function() end },
                    })
                end },
            })
        end },
    } do table.insert(rows, r) end
    if Device:hasFrontlight() then
        table.insert(rows, { "Brightness", function() Device:showLightDialog() end })
    end
    table.insert(rows, { (jump and "☑" or "☐") .. " Jump to next clue after a word", function()
        m.settings.jump_after_word = not jump
        if self.on_setting then self.on_setting("jump_after_word", not jump) end
    end })
    table.insert(rows, { "Close puzzle", function() self:close() end })
    list(title, rows)
end

-- "incomplete", "wrong" (full but not right) or "solved".
function XwScreen:_status()
    if not self.model:is_complete() then return "incomplete" end
    return self.model:is_solved() and "solved" or "wrong"
end

-- Called after anything that may complete the puzzle. Speaks up only when
-- the status changes, so fixing the last wrong square still says "Solved!".
function XwScreen:checkSolved()
    local status = self:_status()
    if status == self.last_status then return end
    self.last_status = status
    if status == "solved" then
        UIManager:show(InfoMessage:new{ text = "Solved!" })
    elseif status == "wrong" then
        UIManager:show(InfoMessage:new{ text = "Not quite right.", timeout = 3 })
    end
end

-- The Kindle's own clock and battery can get drawn over the top of the grid
-- while KOReader runs, and typing only repaints changed squares, so they would
-- stay. Every few seconds, compare the top of the screen with what it should
-- show and repaint just the part that differs (no refresh if nothing does).
local REPAIR_EVERY = 10  -- seconds

function XwScreen:repairTop()
    -- On Kindles with ads, Amazon draws the sleep screen and KOReader shows no
    -- widget for it, so check the sleep flag too.
    if Device.screen_saver_mode or UIManager:getTopmostVisibleWidget() ~= self then return end
    local grid, sbb = self.grid, Screen.bb
    local w, h = self.dimen.w, math.floor(self.dimen.h * 0.1)
    if self:_bar_top() < h then return end
    local want = Blitbuffer.new(w, h, sbb:getType())
    want:setInverse(sbb:getInverse())
    want:paintRect(0, 0, w, h, Blitbuffer.COLOR_WHITE)
    local cells = {}
    for i = 1, #self.model.cells do
        local _, y = grid:cell_rect(i)
        if y < h then table.insert(cells, i) end
    end
    grid:paint_cells(want, cells)

    local x0, y0, x1, y1
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            if sbb:getPixel(x, y):getColor8().a ~= want:getPixel(x, y):getColor8().a then
                x0, x1 = math.min(x0 or x, x), math.max(x1 or x, x)
                y0, y1 = y0 or y, y
            end
        end
    end
    local region
    if x0 then
        region = Geom:new{ x = x0, y = y0, w = x1 - x0 + 1, h = y1 - y0 + 1 }
        sbb:blitFrom(want, x0, y0, x0, y0, region.w, region.h)
        UIManager:setDirty(nil, function() return "ui", region end)
    end
    want:free()
    return region
end

function XwScreen:onShow()
    UIManager:setDirty(self, "full")
    self:_startRepairs()
end

function XwScreen:_startRepairs()
    self:_stopRepairs()
    self._repair = function()
        self:repairTop()
        UIManager:scheduleIn(REPAIR_EVERY, self._repair)
    end
    UIManager:scheduleIn(REPAIR_EVERY, self._repair)
end

function XwScreen:_stopRepairs()
    if self._repair then UIManager:unschedule(self._repair) end
    self._repair = nil
end

function XwScreen:close()
    if self.rebus then self:finishRebus() end
    UIManager:close(self, "full")
    if self.on_close then self.on_close() end
end

-- Save before the Kindle sleeps or KOReader quits, and leave the screen alone
-- while asleep.
function XwScreen:onSuspend()
    self:_stopRepairs()
    if self.on_save then self.on_save() end
end
XwScreen.onCloseWidget = XwScreen.onSuspend

-- KOReader redraws everything 3 seconds after waking; the first check comes
-- after that.
function XwScreen:onResume()
    self:_startRepairs()
end

function XwScreen:onClose()
    self:close()
    return true
end

return XwScreen
