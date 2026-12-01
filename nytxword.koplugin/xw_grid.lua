--[[
Grid widget: draws the puzzle and maps taps to squares.

Look (grayscale e-ink):
  black square      solid black
  cursor square     dark gray
  current word      light gray
  circled square    thin circle inside the square
  wrong (Check)     diagonal slash
  revealed          small black triangle in the bottom-right corner
]]

local Blitbuffer = require("ffi/blitbuffer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local RenderText = require("ui/rendertext")
local Screen = require("device").screen
local Widget = require("ui/widget/widget")

local WHITE = Blitbuffer.COLOR_WHITE
local BLACK = Blitbuffer.COLOR_BLACK
local WORD_BG = Blitbuffer.COLOR_GRAY_D
local CURSOR_BG = Blitbuffer.COLOR_GRAY_9
local LINE = Blitbuffer.COLOR_DARK_GRAY

-- Font:getFace scales sizes by screen DPI; ask for an exact pixel size.
local function face_px(name, px)
    local scale = Screen:scaleBySize(1000) / 1000
    return Font:getFace(name, math.max(6, math.floor(px / scale + 0.5)))
end

local GridWidget = Widget:extend{
    model = nil,
    width = nil,   -- available area
    height = nil,
    pad = 0,       -- margin at the sides and top
}

function GridWidget:init()
    local m = self.model
    -- `pad` pixels of white at the sides and top, so the grid never touches
    -- the edge of the screen.
    local pad = self.pad or 0
    self.cs = math.floor(math.min((self.width - 2 * pad) / m.width,
        (self.height - pad) / m.height))
    local gw, gh = self.cs * m.width, self.cs * m.height
    self.ox = math.floor((self.width - gw) / 2)
    self.oy = pad
    self.dimen = Geom:new{ w = self.width, h = gh + pad }
    self.letter_face = face_px("cfont", self.cs * 0.62)
    self.number_face = face_px("cfont", self.cs * 0.27)
    self.letter_metrics = { self.letter_face.ftsize:getHeightAndAscender() }
    self.number_metrics = { self.number_face.ftsize:getHeightAndAscender() }
    self.rebus_faces = {}
end

-- Smaller face so a rebus entry fits the square.
function GridWidget:_face_for(text)
    if #text <= 1 then return self.letter_face, self.letter_metrics[2] end
    local avail = self.cs - 4
    local px = self.cs * 0.62
    while px > 7 do
        local f = self.rebus_faces[px] or face_px("cfont", px)
        self.rebus_faces[px] = f
        -- measure without a width cap (a cap would clip the measurement)
        if RenderText:sizeUtf8Text(0, 10000, f, text).x <= avail then
            local _, asc = f.ftsize:getHeightAndAscender()
            return f, asc
        end
        px = px - 2
    end
    local f = face_px("cfont", 7)
    local _, asc = f.ftsize:getHeightAndAscender()
    return f, asc
end

-- Screen rectangle of a square, relative to the widget.
function GridWidget:cell_rect(i)
    local r, c = self.model:rc(i)
    return self.ox + (c - 1) * self.cs, self.oy + (r - 1) * self.cs, self.cs, self.cs
end

-- Absolute screen region covering a list of squares (nil if empty).
function GridWidget:region_for(cells)
    local x0, y0, x1, y1
    for _, i in ipairs(cells) do
        local x, y, w, h = self:cell_rect(i)
        x0 = math.min(x0 or x, x); y0 = math.min(y0 or y, y)
        x1 = math.max(x1 or x + w, x + w); y1 = math.max(y1 or y + h, y + h)
    end
    if not x0 then return nil end
    -- one pixel of slack for shared grid lines
    return Geom:new{
        x = self.dimen.x + x0 - 1, y = self.dimen.y + y0 - 1,
        w = x1 - x0 + 2, h = y1 - y0 + 2,
    }
end

-- Square index at absolute screen coordinates, or nil.
function GridWidget:cell_at(px, py)
    local x = px - self.dimen.x - self.ox
    local y = py - self.dimen.y - self.oy
    if x < 0 or y < 0 then return nil end
    local c, r = math.floor(x / self.cs) + 1, math.floor(y / self.cs) + 1
    if c > self.model.width or r > self.model.height then return nil end
    return self.model:index(r, c)
end

local function slash(bb, x, y, s, color)
    for k = 2, s - 3 do
        bb:paintRect(x + k, y + s - 1 - k, 2, 1, color)
    end
end

local function corner_triangle(bb, x, y, s, color)
    local t = math.floor(s / 4)
    for k = 0, t - 1 do
        bb:paintRect(x + s - 1 - k, y + s - t + k, k + 1, 1, color)
    end
end

function GridWidget:paint_cell(bb, x0, y0, i, highlight)
    local m = self.model
    local cell = m.cells[i]
    local x, y, s = x0 + select(1, self:cell_rect(i)), y0 + select(2, self:cell_rect(i)), self.cs
    if cell.block then
        bb:paintRect(x, y, s, s, BLACK)
        return
    end
    local fg = BLACK
    local bg = (i == m.cursor.cell and CURSOR_BG) or (highlight[i] and WORD_BG) or WHITE
    bb:paintRect(x, y, s, s, bg)
    -- grid lines: top and left of every square
    bb:paintRect(x, y, s, 1, LINE)
    bb:paintRect(x, y, 1, s, LINE)

    if cell.circled then
        bb:paintCircle(x + math.floor(s / 2), y + math.floor(s / 2), math.floor(s / 2) - 1, fg, 1)
    end
    if cell.number then
        local _, asc = unpack(self.number_metrics)
        RenderText:renderUtf8Text(bb, x + 2, y + 1 + asc, self.number_face,
            tostring(cell.number), true, false, fg)
    end
    if cell.entry ~= "" then
        local face, asc = self:_face_for(cell.entry)
        local w = RenderText:sizeUtf8Text(0, s, face, cell.entry).x
        -- letters sit a little below centre to leave room for the number
        local baseline = y + math.floor(s * 0.58 + asc * 0.42)
        RenderText:renderUtf8Text(bb, x + math.floor((s - w) / 2) + 1, baseline, face,
            cell.entry, true, false, fg)
    end
    if cell.wrong then slash(bb, x, y, s, fg) end
    if cell.revealed then corner_triangle(bb, x, y, s, fg) end
end

function GridWidget:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local m = self.model
    bb:paintRect(x, y, self.dimen.w, self.dimen.h, WHITE)
    local highlight = m:highlight_set()
    for i = 1, #m.cells do
        self:paint_cell(bb, x, y, i, highlight)
    end
    self:paint_border(bb, x, y)
end

-- Repaint only the given squares, straight into bb at the grid's last
-- painted position (used while typing instead of a full repaint).
function GridWidget:paint_cells(bb, cells)
    local x, y = self.dimen.x, self.dimen.y
    local highlight = self.model:highlight_set()
    for _, i in ipairs(cells) do
        self:paint_cell(bb, x, y, i, highlight)
    end
    self:paint_border(bb, x, y)
end

function GridWidget:paint_border(bb, x, y)
    local m = self.model
    local gw, gh = self.cs * m.width, self.cs * m.height
    -- drawn just inside the grid so it is not clipped when the grid is full width
    bb:paintBorder(x + self.ox, y + self.oy, gw, gh, 2, BLACK)
end

return GridWidget
