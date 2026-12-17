--[[
Tests for the model and parsers. Run from anywhere with LuaJIT:
  luajit nytxword.koplugin/tests/run.lua [sample.puz] [sample-nyt.json]
The sample files are optional; synthetic puzzles are always tested.
]]

local here = arg[0]:match("^(.*)/tests/[^/]*$") or "."
package.path = here .. "/?.lua;" .. here .. "/tests/?.lua;" .. package.path

local Model = require("xw_model")
local Puz = require("xw_puz")
local NYT = require("xw_nyt")
local json = require("json")

local passed, failed = 0, 0
local in_group, group_fail = false, nil
local function ok(cond, msg)
    if in_group then
        if not cond and not group_fail then group_fail = msg end
    elseif cond then passed = passed + 1
    else failed = failed + 1; print("FAIL: " .. msg) end
end
-- Runs fn and counts all its checks as one test, reporting the first failure.
local function group(name, fn)
    in_group, group_fail = true, nil
    fn()
    in_group = false
    ok(group_fail == nil, name .. ": " .. tostring(group_fail))
end
local function eq(a, b, msg)
    ok(a == b, string.format("%s (got %s, want %s)", msg, tostring(a), tostring(b)))
end

local function read(path)
    local f = assert(io.open(path, "rb"))
    local d = f:read("*a"); f:close(); return d
end

local function count(model, pred)
    local n = 0
    for _, c in ipairs(model.cells) do if not c.block and pred(c) then n = n + 1 end end
    return n
end

-- Build a .puz from a grid string ("." = black), clues in .puz order, and
-- optional extra sections. Checksums are left as zero (the reader ignores them).
local function le16(n) return string.char(n % 256, math.floor(n / 256)) end
local function make_puz(width, height, grid, clues, sections)
    local header = "\0\0ACROSS&DOWN\0" .. string.rep("\0", 0x2C - 14)
        .. string.char(width, height) .. le16(#clues) .. le16(1) .. le16(0)
    assert(#header == 0x34)
    local player = grid:gsub("[^.]", "-")
    local body = header .. grid .. player .. "Title\0Author\0Copyright\0"
        .. table.concat(clues, "\0") .. "\0Notes\0"
    for _, s in ipairs(sections or {}) do
        body = body .. s[1] .. le16(#s[2]) .. "\0\0" .. s[2] .. "\0"
    end
    return body
end

------------------------------------------------------------------------------
print("synthetic .puz with circles and rebus")
do
    -- 3x3:  C A T
    --       A . O
    --       B E E   with the top-left square a rebus "CAR" (grid letter C)
    local grid = "CATA.OBEE"
    local clues = { "1A", "1D", "2D", "3A" } -- 1 Across, 1 Down, 2 Down, 3 Across
    local gext = string.char(0x80, 0, 0, 0, 0, 0, 0, 0, 0x80)
    local grbs = string.char(2, 0, 0, 0, 0, 0, 0, 0, 0)
    local m, e = Puz.parse(make_puz(3, 3, grid, clues,
        { { "GEXT", gext }, { "GRBS", grbs }, { "RTBL", " 1:CAR;" } }))
    ok(m, "parse: " .. tostring(e))
    eq(#m.words, 4, "word count")
    eq(m.words[1].text, "1A", "1 Across clue")
    eq(m.words[3].text, "1D", "1 Down clue")
    eq(m.words[4].label, "2", "2 Down label")
    eq(m.words[2].label, "3", "3 Across label")
    eq(m.words[4].text, "2D", "2 Down clue")
    eq(m.cells[1].solution, "CAR", "rebus solution")
    eq(m.cells[1].alts[1], "C", "rebus accepts grid letter")
    ok(m.cells[1].circled and m.cells[9].circled and not m.cells[2].circled, "circles")
    eq(m.meta.notes, "Notes", "notes")
    ok(m.cells[5].block, "black square")
    eq(m.cells[3].number, 2, "numbering")
end

------------------------------------------------------------------------------
print("synthetic NYT JSON with rebus")
do
    local j = {
        constructors = { "A", "B" }, publicationDate = "2026-01-01",
        body = { {
            dimensions = { width = 2, height = 2 },
            cells = {
                { answer = "HEART", label = "1", type = 2, moreAnswers = { valid = { "H" } } },
                { answer = "X", label = "2", type = 1 },
                { answer = "Y", label = "3", type = 1 },
                {},
            },
            clues = {
                { label = "1", direction = "Across", text = { { plain = "a1" } }, cells = { 0, 1 } },
                { label = "1", direction = "Down", text = { { plain = "d1" } }, cells = { 0, 2 } },
            },
        } },
    }
    local m, e = NYT.parse(j)
    ok(m, "parse: " .. tostring(e))
    eq(m.cells[1].solution, "HEART", "rebus answer")
    ok(Model.accepts(m.cells[1], "heart") and Model.accepts(m.cells[1], "H"), "rebus accepts")
    ok(m.cells[1].circled and not m.cells[2].circled, "marked cell")
    ok(m.cells[4].block, "black square")
    eq(m.meta.author, "A and B", "constructors")
    m.cursor.cell = 1
    m:input("heart")
    eq(m.cells[1].entry, "HEART", "rebus entry")
    m:reveal("puzzle")
    ok(m:is_solved(), "solved after reveal")
end

------------------------------------------------------------------------------
print("navigation and entry")
do
    -- 4x4 open grid, words of 4.
    local grid = string.rep("A", 16)
    local clues = {}
    for _ = 1, 8 do table.insert(clues, "c") end
    local m = assert(Puz.parse(make_puz(4, 4, grid, clues)))
    local idx = function(r, c) return m:index(r, c) end
    -- Put the cursor somewhere without going through tap().
    local go = function(i, dir) m.cursor.cell, m.cursor.dir = i, dir or "across" end

    eq(m.cursor.cell, 1, "start cell"); eq(m.cursor.dir, "across", "start dir")
    -- Tapping another square in the word moves the cursor, same direction.
    m:tap(idx(1, 3))
    eq(m.cursor.cell, idx(1, 3), "tap moves cursor")
    eq(m.cursor.dir, "across", "tap in word keeps direction")
    -- Tapping the cursor square toggles direction, and back.
    m:tap(idx(1, 3))
    eq(m.cursor.dir, "down", "tap cursor square -> down")
    m:tap(idx(1, 3))
    eq(m.cursor.dir, "across", "tap cursor square again -> across")
    -- Tap outside the current word keeps direction.
    m:tap(idx(3, 2))
    eq(m.cursor.dir, "across", "tap outside keeps direction")
    m:tap(idx(1, 1))

    -- Typing advances; filling the word stays in place.
    for _, l in ipairs({ "W", "O", "R", "D" }) do m:input(l) end
    eq(m.cursor.cell, idx(1, 4), "stay after finishing word")
    -- Overwriting in a full word steps forward.
    m:tap(idx(1, 2))
    m:input("X")
    eq(m.cursor.cell, idx(1, 3), "overwrite steps forward")
    -- Skips filled squares within the word.
    m:tap(idx(2, 1))
    m:input("A"); m:tap(idx(2, 3)); m:input("B")
    eq(m.cursor.cell, idx(2, 4), "next empty after")
    m:input("C")
    eq(m.cursor.cell, idx(2, 2), "wraps to first empty in word")
    m:input("D")
    eq(m.cursor.cell, idx(2, 2), "finishing in the middle stays")

    -- Backspace clears, then steps back.
    m:backspace()
    eq(m.cells[idx(2, 2)].entry, "", "backspace clears")
    eq(m.cursor.cell, idx(2, 2), "backspace stays when clearing")
    m:backspace()
    eq(m.cursor.cell, idx(2, 1), "backspace on empty steps back")
    eq(m.cells[idx(2, 1)].entry, "", "and clears that square")

    -- Clue-bar arrows: next/previous unfilled clue, Across then Down
    -- (row 1 is full, rows 2-4 and all columns are not).
    go(idx(1, 2))
    m:step_word(1)
    eq(m.cursor.cell, idx(2, 1), "arrow -> next across clue (first empty)")
    m:step_word(1)
    eq(m.cursor.cell, idx(3, 1), "arrow -> row 3")
    m:step_word(-1)
    eq(m.cursor.cell, idx(2, 1), "arrow back")
    go(idx(4, 1))
    m:step_word(1)
    eq(m.cursor.dir, "down", "arrow past the last across -> down")
    eq(m.cursor.cell, idx(2, 1), "at the first down clue's first empty square")
    m:step_word(-1)
    eq(m.cursor.dir, "across", "and back to across")
    eq(m.cursor.cell, idx(4, 1), "at the last across clue")
    go(idx(2, 4), "down")
    m:step_word(1)
    eq(m.cursor.dir, "across", "arrow past the last down -> across")
    eq(m.cursor.cell, idx(2, 1), "skipping the filled first across")

    -- jump_after_word setting.
    m.settings.jump_after_word = true
    go(idx(3, 1))
    for _ = 1, 4 do m:input("Z") end
    eq(m.cursor.cell, idx(4, 1), "jump to next empty word in same direction")
    eq(m.cursor.dir, "across", "jump keeps direction")
    m.settings.jump_after_word = false

    -- Check and reveal.
    local _, wrong = m:check("puzzle")
    ok(wrong > 0, "check finds wrong squares")
    ok(m.cells[idx(1, 1)].wrong, "W marked wrong")
    go(idx(1, 1)); m:input("A")
    ok(not m.cells[idx(1, 1)].wrong, "editing clears wrong mark")
    go(idx(4, 1))
    m:reveal("word")
    eq(m.cells[idx(4, 2)].entry, "A", "reveal word")
    ok(m.cells[idx(4, 2)].revealed, "revealed flag")
    go(idx(4, 2))
    m:input("Q")
    eq(m.cells[idx(4, 2)].entry, "A", "revealed square is locked")

    -- State round trip.
    local state = m:get_state()
    local m2 = assert(Puz.parse(make_puz(4, 4, grid, clues)))
    ok(m2:set_state(state), "set_state")
    group("state round trip", function() for i = 1, 16 do
        eq(m2.cells[i].entry, m.cells[i].entry, "state entry " .. i)
        eq(m2.cells[i].revealed, m.cells[i].revealed, "state revealed " .. i)
        eq(m2.cells[i].wrong, m.cells[i].wrong, "state wrong " .. i)
    end end)
    eq(m2.cursor.cell, m.cursor.cell, "state cursor")

    -- With the whole grid filled, the arrows step through every clue.
    m:reveal("puzzle")
    go(idx(1, 1))
    m:step_word(1)
    eq(m.cursor.cell, idx(2, 1), "arrow on a full grid -> next clue")
end

------------------------------------------------------------------------------
local puz_path, json_path = arg[1], arg[2]
local from_puz, from_json
if puz_path then
    print("sample .puz: " .. puz_path)
    local m, e = Puz.load(puz_path)
    ok(m, "parse sample .puz: " .. tostring(e))
    if m then
        from_puz = m
        print(string.format("  %dx%d, %d words, %d circled, %d rebus; %s / %s",
            m.width, m.height, #m.words, count(m, function(c) return c.circled end),
            count(m, function(c) return #c.solution > 1 end), m.meta.title, m.meta.author))
    end
end
if json_path then
    print("sample NYT JSON: " .. json_path)
    local m, e = NYT.parse(json.decode(read(json_path)))
    ok(m, "parse sample JSON: " .. tostring(e))
    if m then
        from_json = m
        print(string.format("  %dx%d, %d words, %d circled, %d rebus; %s / %s",
            m.width, m.height, #m.words, count(m, function(c) return c.circled end),
            count(m, function(c) return #c.solution > 1 end), m.meta.title, m.meta.author))
        -- NYT numbering must match our own numbering.
        local cells = {}
        for i, c in ipairs(m.cells) do cells[i] = { block = c.block } end
        local words = Model.number_grid(m.width, m.height, cells)
        eq(#words, #m.words, "JSON word count matches computed numbering")
        group("NYT numbers match computed numbering", function()
            for i, c in ipairs(m.cells) do
                if not c.block then eq(cells[i].number, c.number, "number at " .. i) end
            end
        end)
    end
end
if from_puz and from_json and from_puz.meta.author == from_json.meta.author then
    print("comparing .puz and JSON (same puzzle)")
    group("grids, solutions and circles match", function() for i, c in ipairs(from_puz.cells) do
        local d = from_json.cells[i]
        eq(c.block, d.block, "block " .. i)
        if not c.block then
            eq(c.solution, d.solution, "solution " .. i)
            eq(c.circled, d.circled, "circle " .. i)
        end
    end end)
    group("words and clue text match", function() for k, w in ipairs(from_puz.words) do
        local v = from_json.words[k]
        eq(w.label .. w.dir, v.label .. v.dir, "word " .. k)
        eq(table.concat(w.cells, ","), table.concat(v.cells, ","), "word cells " .. k)
        eq(w.text, (v.text:gsub("\226\128\166", "...")), "clue text " .. w.label .. w.dir)
    end end)
end

print("New York date")
group("NYT.today around midnight ET, EST and EDT", function()
    -- Unix time for a UTC date and hour, without the local time zone
    local function utc(y, m, d, h)
        local a = math.floor((14 - m) / 12)
        local yy, mm = y + 4800 - a, m + 12 * a - 3
        local jdn = d + math.floor((153 * mm + 2) / 5) + 365 * yy + math.floor(yy / 4)
            - math.floor(yy / 100) + math.floor(yy / 400) - 32045
        return (jdn - 2440588) * 86400 + h * 3600
    end
    eq(NYT.today(utc(2026, 12, 3, 4)), "2026-12-02", "11pm EST")
    eq(NYT.today(utc(2026, 12, 3, 5)), "2026-12-03", "midnight EST")
    eq(NYT.today(utc(2026, 7, 4, 3)), "2026-07-03", "11pm EDT")
    eq(NYT.today(utc(2026, 7, 4, 4)), "2026-07-04", "midnight EDT")
    eq(NYT.add_days("2026-12-31", 1), "2027-01-01", "add_days over the year")
end)

print("clue italics and streak")
group("parse_markup", function()
    local text, runs = NYT.parse_markup("Star of <i>Tom &amp; Jerry</i>, e.g.")
    eq(text, "Star of Tom & Jerry, e.g.", "text without tags")
    eq(#runs, 3, "runs")
    eq(runs[2].text, "Tom & Jerry", "italic run")
    ok(runs[2].italic and not runs[1].italic and not runs[3].italic, "only the middle is italic")
    text, runs = NYT.parse_markup("H<sub>2</sub>O &#8212; 3 < 4")
    eq(text, "H2O \226\128\148 3 < 4", "other tags dropped")
    eq(runs, nil, "no runs without italics")
end)
group("streak", function()
    local function streak(newest, ...)
        local set = {}
        for _, d in ipairs{ ... } do set["2026-12-" .. d] = true end
        return NYT.streak("2026-12-" .. newest, "2026-12-10", function(d) return set[d] end)
    end
    eq(streak("10", "08", "09", "10"), 3, "through today")
    eq(streak("10", "08", "09"), 2, "today not solved yet")
    eq(streak("10", "07", "08"), 0, "yesterday missed")
    eq(streak("10", "07", "09", "10"), 2, "stops at a gap")
    eq(streak("11", "09", "10", "11"), 3, "tomorrow's counts too")
    eq(streak("11", "09", "10"), 2, "tomorrow's not solved yet")
end)

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
