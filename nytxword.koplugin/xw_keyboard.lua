--[[
Crossword keyboard: three QWERTY rows, with Menu left of Z and Backspace
right of M. No arrow or Tab keys (the clue bar has arrows). Drawn directly
(no per-key widgets) and never redrawn while typing, so key presses cost no
e-ink refresh of their own.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen
local Widget = require("ui/widget/widget")

local function face_px(name, px)
    local scale = Screen:scaleBySize(1000) / 1000
    return Font:getFace(name, math.max(6, math.floor(px / scale + 0.5)))
end

local ROWS = { "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM" }
-- Menu (three-bar icon) sits left of Z, Backspace right of M, each 1.2 keys
-- wide, against the screen edges. No Tab key (the clue bar arrows replace
-- it); Rebus is in the menu.
local SIDE_KEY_W = 1.2

local Keyboard = Widget:extend{
    width = nil,
    height = nil,
}

function Keyboard:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    local row_h = math.floor(self.height / 3)
    local key_w = math.floor(self.width / 10)
    local side = math.floor((self.width - key_w * 10) / 2)
    self.keys = {}
    for r, letters in ipairs(ROWS) do
        local n = #letters
        local x = side + math.floor((10 - n) * key_w / 2)
        for k = 1, n do
            local ch = letters:sub(k, k)
            table.insert(self.keys, { key = ch, label = ch,
                x = x + (k - 1) * key_w, y = (r - 1) * row_h, w = key_w, h = row_h })
        end
    end
    -- third row: [menu] Z..M [backspace]
    local y3 = 2 * row_h
    local sw = math.floor(key_w * SIDE_KEY_W)
    local h3 = self.height - y3
    table.insert(self.keys, { key = "menu", label = "", style = "icon",
        x = side, y = y3, w = sw, h = h3 })
    table.insert(self.keys, { key = "backspace", label = "⌫", style = "symbol",
        x = self.width - side - sw, y = y3, w = sw, h = h3 })
    self.letter_face = face_px("cfont", row_h * 0.5)
    self.small_face = face_px("cfont", row_h * 0.34)
    -- the bold font has no ⌫; the regular one does
    self.symbol_face = face_px("cfont", row_h * 0.55)
end

-- Key name at absolute screen coordinates, or nil.
function Keyboard:key_at(px, py)
    local x, y = px - (self.dimen.x or 0), py - (self.dimen.y or 0)
    for _, k in ipairs(self.keys) do
        if x >= k.x and x < k.x + k.w and y >= k.y and y < k.y + k.h then
            return k.key
        end
    end
end

-- Change a key's label; returns its absolute screen region to refresh.
function Keyboard:set_label(name, label)
    for _, k in ipairs(self.keys) do
        if k.key == name then
            k.label = label
            return Geom:new{ x = self.dimen.x + k.x, y = self.dimen.y + k.y, w = k.w, h = k.h }
        end
    end
end

function Keyboard:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, Blitbuffer.COLOR_WHITE)
    local gap = 3
    for _, k in ipairs(self.keys) do
        local kx, ky, kw, kh = x + k.x + gap, y + k.y + gap, k.w - 2 * gap, k.h - 2 * gap
        bb:paintBorder(kx, ky, kw, kh, 1, Blitbuffer.COLOR_DARK_GRAY, 6)
        if k.style == "icon" and k.label == "" then
            -- three bars
            local bw, bh = math.floor(kw * 0.36), 2
            local bx = kx + math.floor((kw - bw) / 2)
            local cy = ky + math.floor(kh / 2)
            for d = -1, 1 do
                bb:paintRect(bx, cy + d * 6 - 1, bw, bh, Blitbuffer.COLOR_BLACK)
            end
            goto continue
        end
        local face = (k.style == "symbol" and self.symbol_face)
            or (#k.label > 1 and self.small_face) or self.letter_face
        local _, asc = face.ftsize:getHeightAndAscender()
        local h = face.ftsize:getHeightAndAscender()
        local tw = RenderText:sizeUtf8Text(0, kw, face, k.label).x
        local baseline = ky + math.floor((kh - h) / 2 + asc)
        RenderText:renderUtf8Text(bb, kx + math.floor((kw - tw) / 2), baseline, face,
            k.label, true, false, Blitbuffer.COLOR_BLACK)
        ::continue::
    end
end

return Keyboard
