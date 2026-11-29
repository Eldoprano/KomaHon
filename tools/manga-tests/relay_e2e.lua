-- Phone login end to end, device half: the plugin's real HTTP client and
-- trackers/relay.lua against a local komahon-backend PocketBase. Started by
-- relay_e2e.py (which also plays the phone and the mock AniList/MAL); not
-- part of run.py.
--
-- Prints "QR <url>" once it has a session, then "CREDS <json>" with the
-- stored login's fields (token values replaced by their length).
local root = assert(arg[1], "Pass repository root")
local base = assert(os.getenv("MANGA_LIBRARY_LOGIN_URL"), "set MANGA_LIBRARY_LOGIN_URL")
local provider = os.getenv("RELAY_PROVIDER") or "anilist"
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local HTTP = dofile(HERE .. "http.lua")
local Relay = dofile(HERE .. "trackers/relay.lua")
local Trackers = dofile(HERE .. "trackers/init.lua")
local json = require("dkjson")
-- Flushed at once: relay_e2e.py reacts to each line while this runs.
local function say(line) io.stdout:write(line, "\n"); io.stdout:flush() end

assert(Relay.url(HERE) == base, "relay address from the environment")
local real = HTTP.new()
-- The relay is real (local PocketBase); the tracker's own API (checking the
-- token, reading the user name) is answered here.
local http = setmetatable({}, { __index = function(_, k)
    return function(_, req, ...)
        if k == "request" and type(req) == "table" and not tostring(req.url):find("^http://127%.0%.0%.1") then
            local body
            if req.url:find("graphql.anilist.co", 1, true) then
                assert(req.headers.Authorization:find("^Bearer anilist%-access%-token%-"), "AniList gets the relayed token")
                body = { data = { Viewer = { id = 1, name = "e2e-reader", mediaListOptions = { scoreFormat = "POINT_10" } } } }
            elseif req.url:find("api.myanimelist.net/v2/users/@me", 1, true) then
                assert(req.headers.Authorization:find("^Bearer mal%-access%-token%-"), "MAL gets the relayed token")
                body = { id = 2, name = "e2e-mal" }
            else
                error("unexpected request " .. tostring(req.url))
            end
            return { code = 200, body = json.encode(body), headers = {} }
        end
        return real[k](real, req, ...)
    end
end })

local s = Relay.start(http, base, provider)
say("QR " .. s.url)
say("CODE " .. s.code)
local t0 = os.time()
local rounds = 0
local done
repeat
    rounds = rounds + 1
    done = Relay.wait(http, base, s, { max_seconds = 6 })
    say(string.format("[round %d] %s opened=%s elapsed %ds", rounds, done.status, tostring(done.opened), os.time() - t0))
until done.status == "done" or rounds > 40
local creds = Relay.finish(http, Trackers.get(provider == "mal" and "mal" or "anilist"), done)
local shown = {}
for k, v in pairs(creds) do
    shown[k] = (k == "token" or k == "refresh_token") and ("len" .. #v) or v
end
say("CREDS " .. json.encode(shown))
-- The session is gone after the pickup.
local again = Relay.poll(http, base, s)
say("AFTER " .. again.status)
os.exit(0)
