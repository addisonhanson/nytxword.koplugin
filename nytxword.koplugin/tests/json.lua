-- Minimal JSON decoder for tests on the computer (KOReader has its own).
local json = {}

local function err(s, i, msg) error(string.format("json: %s at %d near %q", msg, i, s:sub(i, i + 10))) end

local function skip(s, i) return s:find("[^ \t\r\n]", i) or #s + 1 end

local function utf8(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local escapes = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

local value

local function str(s, i)
    local out, j = {}, i + 1
    while true do
        local c = s:sub(j, j)
        if c == "" then err(s, i, "unterminated string") end
        if c == '"' then return table.concat(out), j + 1 end
        if c == "\\" then
            local e = s:sub(j + 1, j + 1)
            if e == "u" then
                local cp = tonumber(s:sub(j + 2, j + 5), 16)
                j = j + 6
                if cp >= 0xD800 and cp < 0xDC00 and s:sub(j, j + 1) == "\\u" then
                    local lo = tonumber(s:sub(j + 2, j + 5), 16)
                    cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
                    j = j + 6
                end
                table.insert(out, utf8(cp))
            else
                table.insert(out, escapes[e] or err(s, j, "bad escape"))
                j = j + 2
            end
        else
            local k = s:find('["\\]', j) or #s + 1
            table.insert(out, s:sub(j, k - 1))
            j = k
        end
    end
end

value = function(s, i)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == "{" then
        local t = {}
        i = skip(s, i + 1)
        if s:sub(i, i) == "}" then return t, i + 1 end
        while true do
            local k
            k, i = str(s, skip(s, i))
            i = skip(s, i)
            if s:sub(i, i) ~= ":" then err(s, i, "expected :") end
            t[k], i = value(s, i + 1)
            i = skip(s, i)
            c = s:sub(i, i)
            if c == "}" then return t, i + 1 end
            if c ~= "," then err(s, i, "expected , or }") end
            i = i + 1
        end
    elseif c == "[" then
        local t, n = {}, 0
        i = skip(s, i + 1)
        if s:sub(i, i) == "]" then return t, i + 1 end
        while true do
            n = n + 1
            t[n], i = value(s, i)
            i = skip(s, i)
            c = s:sub(i, i)
            if c == "]" then return t, i + 1 end
            if c ~= "," then err(s, i, "expected , or ]") end
            i = i + 1
        end
    elseif c == '"' then
        return str(s, i)
    elseif s:sub(i, i + 3) == "true" then return true, i + 4
    elseif s:sub(i, i + 4) == "false" then return false, i + 5
    elseif s:sub(i, i + 3) == "null" then return nil, i + 4
    else
        local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
        if not num or num == "" then err(s, i, "unexpected character") end
        return tonumber(num), i + #num
    end
end

function json.decode(s)
    local v = value(s, 1)
    return v
end

return json
