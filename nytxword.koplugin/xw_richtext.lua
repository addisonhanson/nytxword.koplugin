--[[
Text that mixes regular and italic, wrapped to a width. KOReader's text
widgets use one font per string, so this lays out one TextWidget per stretch
of same-style text. Used only for clues that have italics (word.runs).
]]

local Font = require("ui/font")
local Geom = require("ui/geometry")
local TextWidget = require("ui/widget/textwidget")
local Widget = require("ui/widget/widget")

local FONTS = { [false] = "NotoSans-Regular.ttf", [true] = "NotoSans-Italic.ttf" }

local RichText = Widget:extend{
    runs = nil,         -- { { text = "...", italic = true|false }, ... }
    font_size = nil,    -- as for Font:getFace
    width = nil,        -- wrap at this width
    align = "left",     -- or "center"
    bold = false,
    fgcolor = nil,
}

function RichText:init()
    self.faces = {}
    for italic, name in pairs(FONTS) do
        self.faces[italic] = Font:getFace(name, self.font_size)
    end
    self.line_h = math.floor(self.faces[false].size * 1.3 + 0.5) -- like TextBoxWidget
    self:_layout()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = #self.lines * self.line_h }
end

function RichText:_text(text, italic)
    return TextWidget:new{ text = text, face = self.faces[italic], bold = self.bold,
        fgcolor = self.fgcolor, padding = 0 }
end

function RichText:_measure(text, italic)
    local t = self:_text(text, italic)
    local w = t:getWidth()
    t:free()
    return w
end

function RichText:_layout()
    -- Words: lists of { text, italic } pieces. A word may change style inside,
    -- as in "<i>Hamlet</i>," which must not break before the comma.
    local words, word = {}, nil
    for _, run in ipairs(self.runs) do
        local italic = run.italic and true or false
        for space, text in run.text:gmatch("(%s*)([^%s]*)") do
            if space ~= "" then word = nil end
            if text ~= "" then
                if not word then
                    word = {}
                    table.insert(words, word)
                end
                table.insert(word, { text = text, italic = italic })
            end
        end
    end

    -- Greedy wrapping; neighbouring pieces of one style are joined again.
    local space_w = self:_measure(" ", false)
    local lines, line, line_w = {}, nil, 0
    for _, wd in ipairs(words) do
        local w = 0
        for _, p in ipairs(wd) do w = w + self:_measure(p.text, p.italic) end
        local new_line = not line or line_w + space_w + w > self.width
        if new_line then
            line, line_w = {}, w
            table.insert(lines, line)
        else
            line_w = line_w + space_w + w
        end
        for k, p in ipairs(wd) do
            local text = (k == 1 and not new_line) and " " .. p.text or p.text
            local last = line[#line]
            if last and last.italic == p.italic then
                last.text = last.text .. text
            else
                table.insert(line, { text = text, italic = p.italic })
            end
        end
    end

    self.lines = {}
    for _, pieces in ipairs(lines) do
        local out = { w = 0 }
        for _, p in ipairs(pieces) do
            local t = self:_text(p.text, p.italic)
            out.w = out.w + t:getWidth()
            table.insert(out, t)
        end
        table.insert(self.lines, out)
    end
end

function RichText:getSize() return self.dimen end

function RichText:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    for k, line in ipairs(self.lines) do
        local px = x
        if self.align == "center" then
            px = x + math.max(0, math.floor((self.width - line.w) / 2))
        end
        for _, t in ipairs(line) do
            local size = t:getSize()
            t:paintTo(bb, px, y + (k - 1) * self.line_h + math.floor((self.line_h - size.h) / 2))
            px = px + size.w
        end
    end
end

function RichText:free()
    for _, line in ipairs(self.lines) do
        for _, t in ipairs(line) do t:free() end
    end
end

return RichText
