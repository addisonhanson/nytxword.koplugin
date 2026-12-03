--[[
Developer hook for driving KOReader's desktop emulator from scripts.
Does nothing unless the NYTXWORD_DEV environment variable names a folder,
which is only set by tools/emulator.sh (never on the Kindle).

Write one command per line to $NYTXWORD_DEV/cmd; the file is consumed and
"ok"/"error: ..." lines are appended to $NYTXWORD_DEV/log.
  shot NAME        save the screen to $NYTXWORD_DEV/NAME.png
  tap X Y          tap at screen coordinates
  hold X Y         long-press at screen coordinates
  call NAME ARG    call plugin:dev_NAME(ARG) (hooks the plugin provides);
                   a returned value is logged on its own line
]]

local Dev = {}

local DIR = os.getenv("NYTXWORD_DEV")

function Dev.enabled() return DIR ~= nil and DIR ~= "" end

local function log(s)
    local f = io.open(DIR .. "/log", "a")
    if f then f:write(s, "\n"); f:close() end
end

local function gesture(kind, x, y)
    local Event = require("ui/event")
    local Geom = require("ui/geometry")
    local UIManager = require("ui/uimanager")
    local time = require("ui/time")
    UIManager:sendEvent(Event:new("Gesture", {
        ges = kind, pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = time.now(),
    }))
end

local function run(plugin, line)
    local cmd, a, b = line:match("^(%S+)%s*(%S*)%s*(.*)$")
    local Screen = require("device").screen
    local UIManager = require("ui/uimanager")
    if cmd == "shot" then
        UIManager:forceRePaint()
        Screen:shot(DIR .. "/" .. a .. ".png")
    elseif cmd == "tap" or cmd == "hold" then
        -- Paint first: widgets learn their positions when painted, as they
        -- would have on a real device before a finger gets there.
        UIManager:forceRePaint()
        gesture(cmd, tonumber(a), tonumber(b))
    elseif cmd == "call" then
        local fn = plugin["dev_" .. a]
        if not fn then error("no hook dev_" .. a) end
        local out = fn(plugin, b ~= "" and b or nil)
        if out ~= nil then log("  -> " .. tostring(out)) end
    else
        error("unknown command")
    end
end

-- Called from each plugin instance's init; the poller starts once and always
-- talks to the newest instance.
function Dev.start(plugin)
    if not Dev.enabled() then return end
    -- KOReader's desktop build reports no frontlight; act like a Kindle that
    -- has one (the KT4 does), so brightness controls show. Its SDL power
    -- driver fakes the light.
    local Device = require("device")
    if not Device:hasFrontlight() then Device.hasFrontlight = function() return true end end
    -- State lives on UIManager, which outlives reloads of plugin modules.
    local UIManager = require("ui/uimanager")
    UIManager._nytxword_dev_plugin = plugin
    if UIManager._nytxword_dev_started then return end
    UIManager._nytxword_dev_started = true
    local path = DIR .. "/cmd"
    local function poll()
        local f = io.open(path, "r")
        if f then
            local text = f:read("*a")
            f:close()
            os.remove(path)
            for line in text:gmatch("[^\n]+") do
                local ok, err = pcall(run, UIManager._nytxword_dev_plugin, line)
                log((ok and "ok: " or "error: ") .. line .. (ok and "" or (" -> " .. tostring(err))))
            end
        end
        UIManager:scheduleIn(0.3, poll)
    end
    UIManager:scheduleIn(0.3, poll)
    log("ready")
end

return Dev
