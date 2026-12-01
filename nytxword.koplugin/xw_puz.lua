--[[
Across Lite .puz reader.

Format reference: https://code.google.com/archive/p/puz/wikis/FileFormat.wiki
Reads the solution grid, the strings (title, author, copyright, clues, notes)
and the extra sections that matter here:
  GEXT  one byte per square; 0x80 = circled
  GRBS  one byte per square; 0 = no rebus, n = key n-1 in RTBL
  RTBL  " 1:HEART; 2:STAR;" rebus answers by key
Saved player state (the player grid, RUSR, LTIM) is ignored; progress is
kept in our own state file. Scrambled puzzles are rejected.

Text in .puz files is ISO-8859-1; it is converted to UTF-8.
]]

local Model = require("xw_model")

local Puz = {}

local function u16(s, pos) -- little-endian, 1-based pos
    local a, b = s:byte(pos, pos + 1)
    return a + b * 256
end

local function latin1_to_utf8(s)
    return (s:gsub("[\128-\255]", function(ch)
        local b = ch:byte()
        return string.char(0xC0 + math.floor(b / 64), 0x80 + b % 64)
    end))
end

-- Parses the extra sections after the strings. Returns { NAME = data }.
local function read_sections(data, pos)
    local sections = {}
    while pos + 8 <= #data do
        local name = data:sub(pos, pos + 3)
        local len = u16(data, pos + 4)
        local body = data:sub(pos + 8, pos + 7 + len)
        if #body < len or not name:match("^%u%u%u%u$") then break end
        sections[name] = body
        pos = pos + 8 + len + 1 -- trailing NUL
    end
    return sections
end

local function parse_rtbl(s)
    local t = {}
    for key, word in s:gmatch("%s*(%d+):([^;]*);") do
        t[tonumber(key)] = word
    end
    return t
end

-- Returns a Model, or nil and an error message.
function Puz.parse(data, opts)
    opts = opts or {}
    if #data < 0x34 or data:sub(0x03, 0x0E) ~= "ACROSS&DOWN\0" then
        return nil, "not a .puz file"
    end
    local width, height = data:byte(0x2D), data:byte(0x2E)
    local nclues = u16(data, 0x2F)
    local scrambled = u16(data, 0x33)
    if scrambled ~= 0 then return nil, "puzzle is scrambled (locked)" end
    local size = width * height
    local grid_pos = 0x35
    local solution = data:sub(grid_pos, grid_pos + size - 1)
    if #solution < size then return nil, "file is truncated" end

    -- Strings: title, author, copyright, clues..., notes.
    local pos = grid_pos + 2 * size
    local strings = {}
    for _ = 1, 3 + nclues + 1 do
        local z = data:find("\0", pos, true)
        if not z then
            -- notes may be missing in old files
            if #strings == 3 + nclues then table.insert(strings, ""); break end
            return nil, "file is truncated"
        end
        table.insert(strings, latin1_to_utf8(data:sub(pos, z - 1)))
        pos = z + 1
    end
    local sections = read_sections(data, pos)
    local gext = sections.GEXT
    local grbs, rtbl = sections.GRBS, sections.RTBL and parse_rtbl(sections.RTBL)

    local cells = {}
    for i = 1, size do
        local ch = solution:sub(i, i)
        if ch == "." or ch == ":" then
            cells[i] = { block = true }
        else
            local cell = { solution = latin1_to_utf8(ch):upper(), alts = {} }
            if gext and #gext >= i and gext:byte(i) % 256 >= 128 then
                cell.circled = true
            end
            if grbs and rtbl and #grbs >= i and grbs:byte(i) > 0 then
                local word = rtbl[grbs:byte(i) - 1]
                if word and #word > 0 then
                    -- Also accept the single letter in the plain grid.
                    cell.alts = { cell.solution }
                    cell.solution = word:upper()
                end
            end
            cells[i] = cell
        end
    end

    local words = Model.number_grid(width, height, cells)
    -- .puz clues are in number order, across before down for the same number.
    local by_num = {}
    for _, w in ipairs(words) do
        local n = tonumber(w.label)
        by_num[n] = by_num[n] or {}
        by_num[n][w.dir] = w
    end
    local order = {}
    for n = 1, #cells do
        local slot = by_num[n]
        if slot then
            if slot.across then table.insert(order, slot.across) end
            if slot.down then table.insert(order, slot.down) end
        end
    end
    if #order ~= nclues then
        return nil, string.format("grid has %d words but file has %d clues", #order, nclues)
    end
    for k, w in ipairs(order) do w.text = strings[3 + k] end

    return Model.new{
        width = width, height = height, cells = cells, words = words,
        title = strings[1], author = strings[2], copyright = strings[3],
        notes = strings[3 + nclues + 1], source = "puz", id = opts.id,
    }
end

function Puz.load(path)
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local data = f:read("*a")
    f:close()
    return Puz.parse(data, { id = path })
end

return Puz
