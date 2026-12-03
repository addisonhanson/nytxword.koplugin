--[[
Month calendar for picking a puzzle date (the home's "Pick a date").

  +------------------------------------------+
  |  ‹          December 2026             ›  |
  |  S    M    T    W    T    F    S         |
  |            1    2    3    4    5         |
  |            ▬    ✓   [3]                  |   bold = saved, ✓ solved,
  |  ...                                     |   bar = started (no legend)
  |                 Close                    |   [ ] = the home card's date
  +------------------------------------------+

Days after the newest puzzle we know of (the home card's date) or before
the first NYT daily (1993-11-21) are gray and can't be tapped. Months change
with the arrows or a swipe; each change is a "ui" refresh of the popup only.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Screen = require("device").screen
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local _ = require("gettext")

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local GRAY = Blitbuffer.COLOR_DARK_GRAY
local LIGHT = Blitbuffer.COLOR_LIGHT_GRAY

local FIRST_DATE = "1993-11-21"  -- first NYT daily crossword in their archive

local function px_size(px)
    local scale = Screen:scaleBySize(1000) / 1000
    return math.max(6, math.floor(px / scale + 0.5))
end
local function face(name, px) return Font:getFace(name, px_size(px)) end

local function iso(y, m, d) return string.format("%04d-%02d-%02d", y, m, d) end

-- Days in the month and weekday of its 1st (1 = Sunday).
local function month_info(y, m)
    local days = os.date("*t", os.time{ year = y, month = m + 1, day = 0, hour = 12 }).day
    local first = os.date("*t", os.time{ year = y, month = m, day = 1, hour = 12 }).wday
    return days, first
end

-- A small mark under the day number: a check (solved) or a progress bar.
local Mark = Widget:extend{ kind = nil, frac = 0, width = 28, height = 10 }

function Mark:getSize() return Geom:new{ w = self.width, h = self.height } end

function Mark:paintTo(bb, x, y)
    local w, h = self.width, self.height
    if self.kind == "solved" then
        -- a check: short stroke down-right, long stroke up-right
        local t = math.max(2, Screen:scaleBySize(2))
        local cx = x + math.floor(w / 2) - math.floor(h * 0.3)
        local base = y + h - 1
        for k = 0, math.floor(h * 0.45) do
            bb:paintRect(cx - math.floor(h * 0.45) + k, base - math.floor(h * 0.45) + k, t, t, BLACK)
        end
        for k = 0, h - 1 do
            bb:paintRect(cx + k, base - k, t, t, BLACK)
        end
    elseif self.kind == "started" then
        local bh = math.max(4, math.floor(h * 0.5))
        local by = y + math.floor((h - bh) / 2)
        bb:paintBorder(x, by, w, bh, 1, BLACK)
        local fw = math.floor((w - 2) * math.min(1, self.frac))
        if fw > 0 then bb:paintRect(x + 1, by + 1, fw, bh - 2, BLACK) end
    end
end

-- One day square; taps go to on_tap when enabled.
local DayCell = InputContainer:extend{
    width = nil, height = nil, day = nil,
    bold = false, enabled = true, mark = nil, frac = 0, framed = false,
    on_tap = nil,
}

function DayCell:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    if self.enabled then
        self.ges_events = {
            TapDay = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        }
    end
    local mark_h = Screen:scaleBySize(10)
    local content = VerticalGroup:new{
        align = "center",
        TextWidget:new{
            text = tostring(self.day), face = face("cfont", 22),
            bold = self.bold, fgcolor = self.enabled and BLACK or LIGHT, padding = 0,
        },
        VerticalSpan:new{ width = Screen:scaleBySize(4) },
        Mark:new{ kind = self.mark, frac = self.frac, width = Screen:scaleBySize(26),
            height = mark_h },
    }
    local inner = CenterContainer:new{
        dimen = Geom:new{ w = self.width, h = self.height }, content }
    if self.framed then
        local inset = Screen:scaleBySize(3)
        local b = Screen:scaleBySize(2)
        inner = CenterContainer:new{
            dimen = Geom:new{ w = self.width, h = self.height },
            FrameContainer:new{
                width = self.width - 2 * inset, height = self.height - 2 * inset,
                bordersize = b, padding = 0, margin = 0, color = BLACK,
                radius = Screen:scaleBySize(8),
                CenterContainer:new{
                    dimen = Geom:new{ w = self.width - 2 * inset - 2 * b,
                        h = self.height - 2 * inset - 2 * b },
                    content,
                },
            },
        }
    end
    self[1] = inner
end

function DayCell:onTapDay()
    if self.on_tap then self.on_tap() end
    return true
end

local Calendar = InputContainer:extend{
    plugin = nil,
    year = nil, month = nil,  -- month shown
    max_date = nil,           -- newest selectable date (YYYY-MM-DD)
    mark_date = nil,          -- framed date (the home card's)
    on_pick = nil,            -- function(date)
    modal = true,
}

function Calendar:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.cell_w = math.floor((sw - 2 * Screen:scaleBySize(20)) / 7)
    self.cell_h = math.max(Screen:scaleBySize(48), math.floor(sh * 0.075))
    self.ges_events = {
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        TapOutside = { GestureRange:new{ ges = "tap", range = self.dimen } },
    }
    self:build()
end

function Calendar:monthOffset(step)
    local m = self.month + step
    local y = self.year
    while m > 12 do m = m - 12; y = y + 1 end
    while m < 1 do m = m + 12; y = y - 1 end
    return y, m
end

function Calendar:canGo(step)
    local y, m = self:monthOffset(step)
    local key = string.format("%04d-%02d", y, m)
    return key >= FIRST_DATE:sub(1, 7) and key <= self.max_date:sub(1, 7)
end

function Calendar:build()
    local p = self.plugin
    local cw, ch = self.cell_w, self.cell_h
    local grid_w = cw * 7
    local pad = Screen:scaleBySize(10)

    -- Header: ‹  December 2026  ›
    local bw = Screen:scaleBySize(56)
    local function arrow(text, step)
        return Button:new{
            text = text, width = bw, height = bw, bordersize = 0, padding = 0,
            text_font_size = px_size(36), text_font_bold = true,
            enabled = self:canGo(step), show_parent = self,
            callback = function() self:turn(step) end,
        }
    end
    local t = os.time{ year = self.year, month = self.month, day = 1, hour = 12 }
    local header = HorizontalGroup:new{
        align = "center",
        arrow("‹", -1),
        CenterContainer:new{
            dimen = Geom:new{ w = grid_w - 2 * bw, h = bw },
            TextWidget:new{ text = os.date("%B %Y", t), face = face("tfont", 26), bold = true },
        },
        arrow("›", 1),
    }

    -- Weekday letters, Sunday first.
    local wk = HorizontalGroup:new{}
    for _, name in ipairs{ "S", "M", "T", "W", "T", "F", "S" } do
        table.insert(wk, CenterContainer:new{
            dimen = Geom:new{ w = cw, h = Screen:scaleBySize(28) },
            TextWidget:new{ text = name, face = face("smallinfofontbold", 16), fgcolor = GRAY },
        })
    end

    -- Day grid: always 6 rows, so the popup keeps its size between months.
    local days, first = month_info(self.year, self.month)
    local rows = VerticalGroup:new{ align = "left" }
    local d = 1 - (first - 1)
    for _ = 1, 6 do
        local row = HorizontalGroup:new{}
        for _ = 1, 7 do
            if d < 1 or d > days then
                table.insert(row, Widget:new{ dimen = Geom:new{ w = cw, h = ch } })
            else
                local date = iso(self.year, self.month, d)
                local name = p:findPuzzle(date)
                local enabled = (date >= FIRST_DATE and date <= self.max_date) or name ~= nil
                local mark, frac
                if name then
                    local st = p:readProgress(p.PUZZLE_DIR .. "/" .. name)
                    if st and st.solved then
                        mark = "solved"
                    elseif st and st.total and st.total > 0 and st.filled and st.filled > 0 then
                        mark, frac = "started", st.filled / st.total
                    end
                end
                table.insert(row, DayCell:new{
                    width = cw, height = ch, day = d,
                    bold = name ~= nil, enabled = enabled, mark = mark, frac = frac or 0,
                    framed = date == self.mark_date,
                    on_tap = function() self:pick(date) end,
                })
            end
            d = d + 1
        end
        table.insert(rows, row)
    end

    -- Close.
    local close = Button:new{
        text = _("Close"), width = grid_w, height = Screen:scaleBySize(52),
        bordersize = 0, padding = 0, text_font_size = px_size(20), text_font_bold = true,
        show_parent = self, callback = function() self:close() end,
    }

    self.frame = FrameContainer:new{
        bordersize = Screen:scaleBySize(2), radius = Screen:scaleBySize(10),
        padding = pad, padding_bottom = 0, margin = 0, background = WHITE, color = BLACK,
        VerticalGroup:new{
            align = "center",
            header,
            wk,
            LineWidget:new{ dimen = Geom:new{ w = grid_w, h = Screen:scaleBySize(1) },
                background = LIGHT },
            VerticalSpan:new{ width = Screen:scaleBySize(4) },
            rows,
            VerticalSpan:new{ width = Screen:scaleBySize(4) },
            LineWidget:new{ dimen = Geom:new{ w = grid_w, h = Screen:scaleBySize(1) },
                background = LIGHT },
            close,
        },
    }
    self[1] = CenterContainer:new{ dimen = Geom:new{ w = self.dimen.w, h = self.dimen.h },
        self.frame }
end

function Calendar:turn(step)
    if not self:canGo(step) then return end
    self.year, self.month = self:monthOffset(step)
    self[1]:free()
    self:build()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

function Calendar:pick(date)
    self:close()
    if self.on_pick then self.on_pick(date) end
end

function Calendar:close()
    UIManager:close(self, "ui", self.frame.dimen)
end

function Calendar:onSwipe(_, ges)
    if ges.direction == "west" then self:turn(1)
    elseif ges.direction == "east" then self:turn(-1) end
    return true
end

-- A tap outside the popup closes it.
function Calendar:onTapOutside(_, ges)
    if self.frame.dimen and not ges.pos:intersectWith(self.frame.dimen) then self:close() end
    return true
end

function Calendar:onClose()
    self:close()
    return true
end

function Calendar:onShow()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
end

return Calendar
