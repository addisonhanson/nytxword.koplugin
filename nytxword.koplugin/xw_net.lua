--[[
NYT downloads (KOReader only).

Token: the NYT-S cookie value, read from <settings dir>/nyt_token.txt.
It is never logged or shown; error messages carry only HTTP status codes.
]]

local DataStorage = require("datastorage")
local https = require("ssl.https")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local json = require("json")

local Net = {}

Net.ORACLE_URL = "https://www.nytimes.com/svc/crosswords/v2/oracle/daily.json"
Net.PUZZLE_URL = "https://www.nytimes.com/svc/crosswords/v6/puzzle/daily/%s.json"
Net.TOKEN_PATH = DataStorage:getSettingsDir() .. "/nyt_token.txt"
-- A browser-like user agent; nil means KOReader's default.
Net.USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"

function Net.read_token()
    local f = io.open(Net.TOKEN_PATH, "r")
    if not f then return nil end
    local token = f:read("*a"):gsub("%s+", "")
    f:close()
    return token ~= "" and token or nil
end

-- GET a URL. Returns body, or nil and a short error (no headers, no token).
function Net.get(url, opts)
    opts = opts or {}
    local chunks = {}
    local headers = { ["Accept"] = "application/json" }
    headers["User-Agent"] = opts.user_agent or Net.USER_AGENT or socketutil.USER_AGENT
    if opts.token then headers["Cookie"] = "NYT-S=" .. opts.token end
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    -- pcall returns ok, then https.request's own results: 1, code, headers, status.
    local ok, res, code, _, status = pcall(https.request, {
        url = url, method = "GET", headers = headers,
        sink = socketutil.table_sink(chunks),
    })
    socketutil:reset_timeout()
    if not ok then return nil, "request failed: " .. tostring(res):sub(1, 120) end
    if not res then return nil, "request failed: " .. tostring(code):sub(1, 120) end
    if code ~= 200 then
        return nil, type(status) == "string" and status or ("HTTP " .. tostring(code))
    end
    return table.concat(chunks)
end

function Net.get_json(url, opts)
    local body, err = Net.get(url, opts)
    if not body then return nil, err end
    local ok, data = pcall(json.decode, body)
    if not ok or type(data) ~= "table" then return nil, "response is not JSON" end
    return data, nil, body
end

-- Latest puzzle date, "YYYY-MM-DD".
function Net.latest_date(opts)
    local data, err = Net.get_json(Net.ORACLE_URL, opts)
    if not data then return nil, err end
    local d = data.results and data.results.current and data.results.current.print_date
    if type(d) ~= "string" then return nil, "no date in daily.json" end
    return d
end

-- Returns decoded puzzle JSON and the raw body.
function Net.puzzle(date, token, opts)
    opts = opts or {}
    opts.token = token
    local data, err, body = Net.get_json(string.format(Net.PUZZLE_URL, date), opts)
    if not data then return nil, err end
    return data, nil, body
end

return Net
