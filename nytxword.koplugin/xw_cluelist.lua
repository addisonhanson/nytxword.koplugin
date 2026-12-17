--[[
Full-screen list of all clues (Across, then Down). Finished clues are
grayed, the current clue is bold; tapping a clue jumps to it. Opens on the
page with the current clue.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Menu = require("ui/widget/menu")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")

local RichText = require("xw_richtext")

local ClueList = {}

-- Menu rows take plain text only, so a clue with italics is an empty row with
-- a RichText painted on top, shrunk to fit the way Menu does it.
local function paint_rich(row)
    local item = row.entry
    local pad = Size.padding.fullscreen
    local size, min = row.font_size, math.max(12, row.font_size - 8)
    local box
    repeat
        if box then box:free() end
        box = RichText:new{ runs = item.runs, font_size = size, width = row.dimen.w - 2 * pad,
            bold = item.bold, fgcolor = item.dim and Blitbuffer.COLOR_DARK_GRAY or nil }
        size = size - 1
    until box:getSize().h <= row.dimen.h - 2 * row.linesize or size < min
    local paint = row.paintTo
    row.paintTo = function(self, bb, x, y)
        paint(self, bb, x, y)
        box:paintTo(bb, x + pad, y + math.floor((self.dimen.h - box:getSize().h) / 2))
    end
end

local ClueMenu = Menu:extend{}

function ClueMenu:updateItems(...)
    Menu.updateItems(self, ...)
    for _, row in ipairs(self.item_group) do
        if row.entry and row.entry.runs then paint_rich(row) end
    end
end

-- on_pick(word) is called with the chosen word after the list closes.
function ClueList.show(model, on_pick)
    local items, current = {}, 1
    local last_dir
    for _, w in ipairs(model.words) do
        if w.dir ~= last_dir then
            last_dir = w.dir
            table.insert(items, {
                text = w.dir == "across" and "ACROSS" or "DOWN",
                bold = true, select_enabled = false,
            })
        end
        local is_current = w == model:current_word()
        local runs
        if w.runs then
            -- no-break space: RichText collapses ordinary double spaces
            runs = { { text = w.label .. ".\194\160 ", italic = false } }
            for _, r in ipairs(w.runs) do table.insert(runs, r) end
        end
        table.insert(items, {
            text = runs and "" or w.label .. ".  " .. (w.text or ""),
            runs = runs,
            bold = is_current or nil,
            dim = model:word_filled(w) or nil,
            callback = function() on_pick(w) end,
        })
        if is_current then current = #items end
    end
    local menu
    menu = ClueMenu:new{
        title = model.meta.title or "Clues",
        item_table = items,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        is_enable_shortcut = false,
        multilines_show_more_text = true,
        close_callback = function() UIManager:close(menu) end,
    }
    menu:switchItemTable(nil, items, current)
    UIManager:show(menu)
    return menu
end

return ClueList
