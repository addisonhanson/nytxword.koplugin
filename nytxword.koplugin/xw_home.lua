--[[
Crossword home screen: the plugin's main page.

  Crossword                              [gear]
  +------------------------------------------+
  | TODAY  (or TOMORROW)        5 day streak |
  | Wednesday                                |
  | December 2, 2026 · Constructor           |
  | [=========-------------]   40%           |
  +------------------------------------------+
  Puzzles                          < 1 / 3 >
  Tue, Dec 1      Constructor    [===--] 40%
  ...
  [ Last 7 days | Pick a date | KOReader | Kindle ]   (KOReader small, gray)

The card shows today's puzzle, or tomorrow's once NYT has published it
(see NytXword:cardDate); the list has every other saved puzzle.

Tap a puzzle to open it, hold to delete it. Paging is by the arrows or a
swipe. All repaints are "ui" refreshes; only the first show flashes.

The home asks its plugin for everything (listing, progress, downloading,
opening), see main.lua.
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
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local ProgressWidget = require("ui/widget/progresswidget")
local RightContainer = require("ui/widget/container/rightcontainer")
local Device = require("device")
local Screen = Device.screen
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local GRAY = Blitbuffer.COLOR_DARK_GRAY     -- secondary text
local LIGHT = Blitbuffer.COLOR_LIGHT_GRAY   -- separators

-- Font:getFace scales sizes by screen DPI; ask for an exact pixel size.
local function px_size(px)
    local scale = Screen:scaleBySize(1000) / 1000
    return math.max(6, math.floor(px / scale + 0.5))
end
local function face(name, px) return Font:getFace(name, px_size(px)) end

local function date_time(iso)
    local y, mo, d = tostring(iso or ""):match("^(%d+)-(%d+)-(%d+)")
    if not y then return nil end
    return os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }
end

-- Progress of a puzzle: "none", "started" (with fraction) or "solved".
local function progress_state(st)
    if st and st.solved then return "solved", 1 end
    if st and st.total and st.total > 0 and st.filled and st.filled > 0 then
        return "started", st.filled / st.total
    end
    return "none", 0
end

-- Whole percent, but never 0% once something is filled in.
local function percent(frac)
    return string.format("%d%%", math.max(1, math.floor(100 * frac)))
end

-- A tappable/holdable area with a fixed size.
local TapArea = InputContainer:extend{
    width = nil, height = nil,
    on_tap = nil, on_hold = nil,
}

function TapArea:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        TapArea = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldArea = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
    }
end

function TapArea:onTapArea()
    if self.on_tap then self.on_tap() end
    return true
end

function TapArea:onHoldArea()
    if self.on_hold then self.on_hold() end
    return true
end

-- A small sun (brightness) icon: a ring with eight rays. KOReader ships no
-- such icon, so it is drawn here.
local Sun = TapArea:extend{ size = 30 }

function Sun:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local cx = x + math.floor(self.dimen.w / 2)
    local cy = y + math.floor(self.dimen.h / 2)
    local s = self.size
    local r = math.floor(s * 0.2)
    local t = math.max(2, math.floor(s / 14))
    bb:paintCircle(cx, cy, r, BLACK, t)
    local r1, r2 = math.floor(s * 0.32), math.floor(s * 0.48)
    for k = 0, 7 do
        local a = k * math.pi / 4
        local ca, sa = math.cos(a), math.sin(a)
        for d = r1, r2 do
            local px = cx + math.floor(ca * d + 0.5) - math.floor(t / 2)
            local py = cy + math.floor(sa * d + 0.5) - math.floor(t / 2)
            bb:paintRect(px, py, t, t, BLACK)
        end
    end
end

local Home = InputContainer:extend{
    plugin = nil,
    covers_fullscreen = true,
    page = 1,
}

function Home:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.margin = math.floor(sw * 0.04)          -- 24px on 600
    self.inner_w = sw - 2 * self.margin
    self.row_h = math.max(Screen:scaleBySize(48), math.floor(sh * 0.08)) -- 64px on 800
    self.bar_h = math.max(Screen:scaleBySize(48), math.floor(sh * 0.075)) -- 60px
    self.ges_events = {
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    self:build()
end

-- Everything the screen shows, read fresh from disk.
function Home:load()
    local p = self.plugin
    -- the card's puzzle is left out of the list (only that one)
    self.card_date, self.card_kind = p:cardDate()
    self.card_name = p:findPuzzle(self.card_date)
    self.names = {}
    for _, name in ipairs(p:listPuzzles()) do
        if name ~= self.card_name then table.insert(self.names, name) end
    end
end

function Home:build()
    self:load()
    local sw, sh = self.dimen.w, self.dimen.h

    self.title_bar = TitleBar:new{
        width = sw,
        fullscreen = true,
        title = _("Crossword"),
        title_face = face("tfont", 30),
        align = "left",
        title_h_padding = self.margin,
        with_bottom_line = true,
        bottom_line_color = BLACK,
        right_icon = "appbar.settings",
        right_icon_size_ratio = 0.7,
        right_icon_tap_callback = function() self.plugin:showSettings(self) end,
        right_icon_hold_callback = false,
        right_icon_allow_flash = false,
        show_parent = self,
    }
    local title = self.title_bar
    if Device:hasFrontlight() then
        -- brightness button just left of the gear
        local th = self.title_bar:getSize().h
        local gear_w = self.title_bar.right_button and self.title_bar.right_button:getSize().w
            or Screen:scaleBySize(48)
        local sun_w = Screen:scaleBySize(52)
        local sun = Sun:new{
            width = sun_w, height = th - Screen:scaleBySize(4),
            size = Screen:scaleBySize(26),
            on_tap = function() Device:showLightDialog() end,
        }
        sun.overlap_offset = { sw - gear_w - sun_w + Screen:scaleBySize(16), 0 }
        title = OverlapGroup:new{
            dimen = Geom:new{ w = sw, h = th },
            allow_mirroring = false,
            self.title_bar,
            sun,
        }
    end
    local card = self:buildToday()
    local actions = self:buildActions()

    local fixed = self.title_bar:getSize().h + card:getSize().h + actions:getSize().h
    local header_h = math.floor(self.row_h * 0.85)
    local gap_above_card = math.floor(self.margin * 0.75)
    local gap_below_card = math.floor(self.margin * 0.5)
    local list_h = sh - fixed - header_h - gap_above_card - gap_below_card
    self.per_page = math.max(1, math.floor(list_h / self.row_h))
    self.pages = math.max(1, math.ceil(#self.names / self.per_page))
    self.page = math.min(math.max(1, self.page), self.pages)

    self.list_slot = VerticalGroup:new{ align = "left" }
    self:fillList(list_h, header_h)

    self[1] = FrameContainer:new{
        width = sw, height = sh, padding = 0, bordersize = 0, margin = 0,
        background = WHITE,
        OverlapGroup:new{
            dimen = Geom:new{ w = sw, h = sh },
            VerticalGroup:new{
                align = "center",
                title,
                VerticalSpan:new{ width = gap_above_card },
                card,
                VerticalSpan:new{ width = gap_below_card },
                self.list_slot,
            },
            -- the action bar sits at the very bottom
            VerticalGroup:new{
                align = "left",
                VerticalSpan:new{ width = sh - actions:getSize().h },
                actions,
            },
        },
    }
end

-- The big "Today" card.
function Home:buildToday()
    local p = self.plugin
    local pad = math.floor(self.margin * 0.75)
    local border = Screen:scaleBySize(2)
    local w = self.inner_w
    local content_w = w - 2 * pad - 2 * border
    local t = date_time(self.card_date)
    local kicker = ({ today = _("TODAY"), tomorrow = _("TOMORROW"),
        latest = _("LATEST PUZZLE") })[self.card_kind] or _("TODAY")

    local path = self.card_name and (p.PUZZLE_DIR .. "/" .. self.card_name)
    local byline = path and p:puzzleAuthor(path)
    local subtitle = os.date("%B ", t) .. tonumber(os.date("%d", t)) .. os.date(", %Y", t)
    if byline then subtitle = subtitle .. "  ·  " .. byline end

    local status
    if not path then
        status = self:statusLine(content_w, { text = _("Not downloaded yet"), pill = _("Download") })
    else
        local state, frac = progress_state(p:readProgress(path))
        if state == "solved" then
            status = self:statusLine(content_w, { text = _("Solved ✓"), bold = true })
        elseif state == "started" then
            status = self:statusLine(content_w,
                { frac = frac, label = percent(frac), pill = _("Continue") })
        else
            status = self:statusLine(content_w, { text = _("Not started"), pill = _("Start") })
        end
    end

    -- "TODAY" on the left, the streak (if any) on the right
    local top = TextWidget:new{ text = kicker, face = face("smallinfofontbold", 15),
        fgcolor = GRAY, padding = 0 }
    local streak = p:streak()
    if streak > 0 then
        local label = TextWidget:new{ text = string.format(_("%d day streak"), streak),
            face = face("smallinfofontbold", 17), padding = 0 }
        local h = label:getSize().h
        local label_w = label:getSize().w
        top = HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = content_w - label_w, h = h }, top },
            label,
        }
    end

    local inner = VerticalGroup:new{
        align = "left",
        top,
        VerticalSpan:new{ width = 4 },
        TextWidget:new{ text = os.date("%A", t), face = face("tfont", 36),
            bold = true, padding = 0, max_width = content_w },
        VerticalSpan:new{ width = 4 },
        TextWidget:new{ text = subtitle, face = face("cfont", 18), fgcolor = GRAY,
            padding = 0, max_width = content_w },
        VerticalSpan:new{ width = math.floor(pad * 0.9) },
        status,
    }
    local frame = FrameContainer:new{
        width = w, padding = pad, bordersize = border, margin = 0,
        radius = Screen:scaleBySize(8), background = WHITE, color = BLACK,
        inner,
    }
    local area = TapArea:new{
        width = w, height = frame:getSize().h,
        on_tap = function() self.plugin:openToday(self) end,
        on_hold = path and function()
            self.plugin:confirmDelete(self.card_name, function() self:rebuild() end)
        end or nil,
    }
    area[1] = frame
    return area
end

-- The card's bottom line, one of:
--   [progress bar======----]  40%        (o.frac, o.label)
--   Some text                 [ Pill ]   (o.text, o.pill)
function Home:statusLine(w, o)
    local h = Screen:scaleBySize(40)
    local gap = Screen:scaleBySize(16)
    local rights = {}
    if o.label then
        table.insert(rights, TextWidget:new{ text = o.label, face = face("cfont", 22),
            bold = true, padding = 0 })
    end
    if o.pill then
        local label = TextWidget:new{ text = o.pill, face = face("cfont", 19), bold = true,
            fgcolor = WHITE, padding = 0 }
        table.insert(rights, FrameContainer:new{
            bordersize = 0, margin = 0, background = BLACK,
            radius = math.floor(h / 2),
            padding = 0, padding_left = Screen:scaleBySize(22), padding_right = Screen:scaleBySize(22),
            CenterContainer:new{ dimen = Geom:new{ w = label:getSize().w, h = h }, label },
        })
    end
    local right_w = 0
    for _, r in ipairs(rights) do right_w = right_w + gap + r:getSize().w end
    local left_w = w - right_w
    local left
    if o.frac then
        left = ProgressWidget:new{
            width = left_w, height = Screen:scaleBySize(14),
            percentage = o.frac, margin_h = 0, margin_v = 0,
            radius = Screen:scaleBySize(7), bordersize = Screen:scaleBySize(1),
            fillcolor = BLACK, bgcolor = WHITE,
        }
    else
        left = TextWidget:new{ text = o.text, face = face("cfont", 20), padding = 0,
            bold = o.bold, max_width = left_w }
    end
    local row = HorizontalGroup:new{
        align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = left_w, h = h }, left },
    }
    for _, r in ipairs(rights) do
        table.insert(row, HorizontalSpan:new{ width = gap })
        table.insert(row, CenterContainer:new{ dimen = Geom:new{ w = r:getSize().w, h = h }, r })
    end
    return row
end

-- The list header plus one page of rows.
function Home:fillList(list_h, header_h)
    self.list_h, self.header_h = list_h or self.list_h, header_h or self.header_h
    local slot = self.list_slot
    for i = #slot, 1, -1 do table.remove(slot, i) end
    slot:resetLayout()

    -- Header: "Puzzles" ............ ‹  1 / 3  ›
    local hh = self.header_h
    local title = TextWidget:new{ text = _("Puzzles"), face = face("smallinfofontbold", 20),
        padding = 0 }
    local right = HorizontalGroup:new{ align = "center" }
    if self.pages > 1 then
        local bw = Screen:scaleBySize(48)
        local function arrow(text, step, enabled)
            return Button:new{
                text = text, width = bw, height = hh, bordersize = 0, padding = 0,
                text_font_size = px_size(34), text_font_bold = true,
                enabled = enabled, show_parent = self,
                callback = function() self:turnPage(step) end,
            }
        end
        table.insert(right, arrow("‹", -1, self.page > 1))
        table.insert(right, TextWidget:new{
            text = string.format("%d / %d", self.page, self.pages),
            face = face("cfont", 17), fgcolor = GRAY, padding = 0 })
        table.insert(right, arrow("›", 1, self.page < self.pages))
    end
    local right_w = right:getSize().w
    table.insert(slot, HorizontalGroup:new{
        align = "center",
        HorizontalSpan:new{ width = self.margin },
        LeftContainer:new{ dimen = Geom:new{ w = self.inner_w - right_w, h = hh }, title },
        right,
    })
    table.insert(slot, LineWidget:new{
        dimen = Geom:new{ w = self.dimen.w, h = Screen:scaleBySize(2) },
        background = BLACK,
    })

    if #self.names == 0 then
        table.insert(slot, CenterContainer:new{
            dimen = Geom:new{ w = self.dimen.w, h = self.row_h * 2 },
            TextBoxWidget:new{
                text = _("No other puzzles yet.\nTap “Last 7 days” to get the past week."),
                face = face("cfont", 18), fgcolor = GRAY, alignment = "center",
                width = self.inner_w,
            },
        })
        return
    end

    local first = (self.page - 1) * self.per_page + 1
    for k = first, math.min(#self.names, first + self.per_page - 1) do
        if k > first then
            table.insert(slot, HorizontalGroup:new{
                HorizontalSpan:new{ width = self.margin },
                LineWidget:new{
                    dimen = Geom:new{ w = self.inner_w, h = Screen:scaleBySize(1) },
                    background = LIGHT,
                },
            })
        end
        table.insert(slot, self:buildRow(self.names[k]))
    end
end

-- One puzzle row:  Tue, Dec 1          [=====-----]  40%
--                  Constructor
function Home:buildRow(name)
    local p = self.plugin
    local path = p.PUZZLE_DIR .. "/" .. name
    local w = self.inner_w
    local h = self.row_h - Screen:scaleBySize(1)
    local t = date_time(name)
    local title = t and (os.date("%a, %b ", t) .. tonumber(os.date("%d", t)))
        or name:gsub("%.%w+$", "")
    local sub = p:puzzleAuthor(path)
    if t and tonumber(os.date("%Y", t)) ~= tonumber(os.date("%Y")) then
        sub = os.date("%Y", t) .. (sub and ("  ·  " .. sub) or "")
    end

    local right_w = math.floor(w * 0.36)
    local left_w = w - right_w - Screen:scaleBySize(12)
    local left = VerticalGroup:new{
        align = "left",
        TextWidget:new{ text = title, face = face("cfont", 21), bold = true, padding = 0,
            max_width = left_w },
    }
    if sub then
        table.insert(left, VerticalSpan:new{ width = 2 })
        table.insert(left, TextWidget:new{ text = sub, face = face("cfont", 15),
            fgcolor = GRAY, padding = 0, max_width = left_w })
    end

    local state, frac = progress_state(p:readProgress(path))
    local pct_face = face("cfont", 18)
    local pct_w = TextWidget:new{ text = "100%", face = pct_face, bold = true }:getSize().w
    local right
    if state == "none" then
        right = TextWidget:new{ text = _("Not started"), face = face("cfont", 17),
            fgcolor = GRAY, padding = 0 }
    elseif state == "solved" then
        right = TextWidget:new{ text = _("Solved ✓"), face = pct_face, bold = true, padding = 0 }
    else
        local bar_w = right_w - pct_w - Screen:scaleBySize(10)
        right = HorizontalGroup:new{
            align = "center",
            ProgressWidget:new{
                width = bar_w, height = Screen:scaleBySize(10),
                percentage = frac, margin_h = 0, margin_v = 0,
                radius = Screen:scaleBySize(5), bordersize = Screen:scaleBySize(1),
                fillcolor = BLACK, bgcolor = WHITE,
            },
            HorizontalSpan:new{ width = Screen:scaleBySize(10) },
            RightContainer:new{
                dimen = Geom:new{ w = pct_w, h = pct_face.size },
                TextWidget:new{ text = percent(frac),
                    face = pct_face, bold = true, padding = 0 },
            },
        }
    end

    local area = TapArea:new{
        width = self.dimen.w, height = h,
        on_tap = function() p:openPuzzle(path, function() self:rebuild() end) end,
        on_hold = function() p:confirmDelete(name, function() self:rebuild() end) end,
    }
    area[1] = HorizontalGroup:new{
        align = "center",
        HorizontalSpan:new{ width = self.margin },
        LeftContainer:new{ dimen = Geom:new{ w = left_w, h = h }, left },
        HorizontalSpan:new{ width = w - left_w - right_w },
        RightContainer:new{ dimen = Geom:new{ w = right_w, h = h }, right },
    }
    return CenterContainer:new{ dimen = Geom:new{ w = self.dimen.w, h = h }, area }
end

-- Bottom bar: buttons with thin dividers. "KOReader" (KOReader's file
-- browser) is rarely used, so it gets a narrower slot and small gray text.
function Home:buildActions()
    local sw = self.dimen.w
    local p = self.plugin
    local items = {
        { _("Last 7 days"), function()
            p:online(function() p:syncRecent(7, function() self:rebuild() end) end)
        end },
        { _("Pick a date"), function() p:pickDate(function() self:rebuild() end) end },
        { _("KOReader"), function() p:goToLibrary() end, subtle = true },
        { _("Kindle"), function() p:exitKOReader() end },  -- quit KOReader, back to the Kindle home
    }
    local sep = Screen:scaleBySize(1)
    local avail = sw - sep * (#items - 1)
    local weight = 0
    for _, it in ipairs(items) do weight = weight + (it.subtle and 0.75 or 1) end
    local used = 0
    local row = HorizontalGroup:new{ align = "center" }
    for k, it in ipairs(items) do
        if k > 1 then
            table.insert(row, LineWidget:new{
                dimen = Geom:new{ w = sep, h = math.floor(self.bar_h * 0.5) },
                background = GRAY,
            })
        end
        local w = (k == #items) and (avail - used)
            or math.floor(avail * (it.subtle and 0.75 or 1) / weight)
        used = used + w
        local btn = Button:new{
            text = it[1], callback = it[2],
            width = w,
            height = self.bar_h, bordersize = 0, padding = 0, radius = 0,
            text_font_size = px_size(it.subtle and 15 or 19),
            text_font_bold = not it.subtle,
            show_parent = self,
        }
        if it.subtle and btn.label_widget then btn.label_widget.fgcolor = GRAY end
        table.insert(row, btn)
    end
    return VerticalGroup:new{
        align = "left",
        LineWidget:new{ dimen = Geom:new{ w = sw, h = Screen:scaleBySize(2) }, background = BLACK },
        row,
    }
end

function Home:turnPage(step)
    local page = math.min(math.max(1, self.page + step), self.pages)
    if page == self.page then return end
    self.page = page
    self:fillList()
    UIManager:setDirty(self, "ui")
end

function Home:onSwipe(_, ges)
    if ges.direction == "west" then self:turnPage(1)
    elseif ges.direction == "east" then self:turnPage(-1) end
    return true
end

-- Re-read puzzles and progress (after closing a puzzle, a download, a delete).
function Home:rebuild()
    if self[1] then self[1]:free() end
    self:build()
    UIManager:setDirty(self, "ui")
end

function Home:onShow()
    UIManager:setDirty(self, "full")
end

function Home:onClose()
    self.plugin:closeHome()
    return true
end

return Home
