--[[
Full-screen list of all clues (Across, then Down). Finished clues are
grayed, the current clue is bold; tapping a clue jumps to it. Opens on the
page with the current clue.
]]

local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")

local ClueList = {}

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
        table.insert(items, {
            text = w.label .. ".  " .. (w.text or ""),
            bold = is_current or nil,
            dim = model:word_filled(w) or nil,
            callback = function() on_pick(w) end,
        })
        if is_current then current = #items end
    end
    local menu
    menu = Menu:new{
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
