--[[
NYT puzzle JSON (svc/crosswords/v6/puzzle/daily/YYYY-MM-DD.json) -> Model.

Takes the already-decoded JSON table, so it works with any JSON library.
Fields used:
  constructors, editor, copyright, publicationDate, notes
  body[1].dimensions.{width,height}
  body[1].cells[]   {} = black square; answer; label; type (1 = plain,
                    anything else = marked, drawn as a circle);
                    moreAnswers.valid = other accepted answers
  body[1].clues[]   label, direction ("Across"/"Down"), text[1].plain, cells
                    (0-based cell indexes)
]]

local Model = require("xw_model")

local NYT = {}

-- KOReader's JSON library decodes null as a sentinel function; treat any
-- non-plain value as missing.
local function v(x)
    local t = type(x)
    if t == "string" or t == "number" or t == "boolean" or t == "table" then return x end
    return nil
end

local function plain_text(clue)
    local t = clue.text
    if type(t) == "table" and type(t[1]) == "table" then
        local s = t[1].plain or t[1].formatted
        return type(s) == "string" and s or ""
    end
    return type(t) == "string" and t or ""
end

local function notes_text(json)
    local notes = json.notes or (json.body and json.body[1] and json.body[1].notes)
    if type(notes) ~= "table" then return type(notes) == "string" and notes or nil end
    local parts = {}
    for _, n in ipairs(notes) do
        local s = type(n) == "table" and (n.text or n.plain) or n
        if type(s) == "string" and s ~= "" then table.insert(parts, s) end
    end
    return #parts > 0 and table.concat(parts, "\n") or nil
end

-- Returns a Model, or nil and an error message.
function NYT.parse(json)
    local body = type(json) == "table" and json.body and json.body[1]
    if not body or not body.dimensions or not body.cells or not body.clues then
        return nil, "unexpected NYT puzzle format"
    end
    local width, height = body.dimensions.width, body.dimensions.height
    if #body.cells ~= width * height then
        return nil, "cell count does not match grid size"
    end

    local cells = {}
    for i, src in ipairs(body.cells) do
        if type(src) ~= "table" or type(src.answer) ~= "string" then
            cells[i] = { block = true }
        else
            local alts = {}
            local more = type(src.moreAnswers) == "table" and src.moreAnswers.valid
            if type(more) == "table" then
                for _, a in ipairs(more) do
                    if type(a) == "string" then table.insert(alts, a) end
                end
            end
            cells[i] = {
                solution = src.answer:upper(),
                alts = alts,
                number = tonumber(v(src.label)),
                circled = (v(src.type) and src.type ~= 1) or nil,
            }
        end
    end

    local across, down = {}, {}
    for _, clue in ipairs(body.clues) do
        local dir = tostring(v(clue.direction) or ""):lower()
        if dir ~= Model.ACROSS and dir ~= Model.DOWN then
            return nil, "unknown clue direction: " .. tostring(clue.direction)
        end
        local w = { dir = dir, label = tostring(v(clue.label)), text = plain_text(clue), cells = {} }
        for _, c in ipairs(v(clue.cells) or {}) do
            local ci = c + 1
            if not cells[ci] or cells[ci].block then
                return nil, "clue " .. w.label .. " points at a black square"
            end
            table.insert(w.cells, ci)
        end
        table.insert(dir == Model.ACROSS and across or down, w)
    end
    for _, w in ipairs(down) do table.insert(across, w) end

    local authors = type(json.constructors) == "table" and table.concat(json.constructors, " and ") or nil
    local date = v(json.publicationDate)
    return Model.new{
        width = width, height = height, cells = cells, words = across,
        title = date and ("NY Times " .. date) or "NY Times",
        author = authors, copyright = v(json.copyright),
        notes = notes_text(json), date = date, source = "nyt",
        id = v(json.id) and tostring(json.id),
    }
end

return NYT
