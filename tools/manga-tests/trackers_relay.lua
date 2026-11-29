-- Phone login relay client (trackers/relay.lua), mocked HTTP. Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin, C = M.setup(repo)
local Relay = dofile(plugin .. "trackers/relay.lua")
local AniList = dofile(plugin .. "trackers/anilist.lua")
local MAL = dofile(plugin .. "trackers/myanimelist.lua")
local check, fails = M.check, M.fails
local BASE = "https://login.example.org/api/komahon/login"
local SID = string.rep("S", 40)

-- ---------------------------------------------------------------- config
check(Relay.supports("anilist") and Relay.supports("mal") and not Relay.supports("kitsu"), "AniList and MAL only")
check(Relay.valid_base(BASE .. "/") == BASE, "trailing slash dropped")
check(Relay.valid_base("http://example.org/x") == nil, "plain http refused for real hosts")
check(Relay.valid_base("http://127.0.0.1:8090/api/komahon/login") ~= nil, "http allowed for a local test server")
check(Relay.valid_base("https://exa mple.org") == nil and Relay.valid_base(nil) == nil, "junk refused")
local dir = os.tmpname(); os.remove(dir); os.execute("mkdir -p " .. dir)
local function write(name, text) local f = assert(io.open(dir .. "/" .. name, "w")); f:write(text); f:close() end
write("buildconfig.lua", "return { login_url = nil }")
check(Relay.url(dir .. "/") == nil or os.getenv("MANGA_LIBRARY_LOGIN_URL"), "no relay without login_url")
write("buildconfig.local.lua", "return { login_url = 'https://login.example.org/api/komahon/login' }")
check(Relay.url(dir .. "/") == BASE or os.getenv("MANGA_LIBRARY_LOGIN_URL"), "buildconfig.local.lua sets the relay")
os.execute("rm -rf " .. dir)
local shipped = Relay.url(plugin)
check(shipped == nil or shipped:match("^https://"), "the plugin's own config is empty or https")

-- ----------------------------------------------------------------- start
local function start_step(extra)
    return { url = BASE .. "/start", method = "POST", check = function(req, body)
        check(body.provider == "anilist", "start sends the provider")
        check(req.allow_http == false and req.headers["Content-Type"] == "application/json", "JSON over https only")
    end, body = extra or { id = SID, code = "ABCD-EFGH", url = "https://login.example.org/api/komahon/login/ABCDEFGH",
        page = "https://login.example.org/api/komahon/login", expires_in = 600, interval = 3 } }
end
local http = M.http({ start_step() })
local s = Relay.start(http, BASE, "anilist")
check(s.id == SID and s.code == "ABCD-EFGH" and s.provider == "anilist" and s.interval == 3, "session parsed")
check(s.deadline == M.NOW + 605, "deadline from expires_in")
http:done()
s = Relay.start(M.http({ start_step({ id = SID, code = "X", url = "u", expires_in = 999999, interval = 0 }) }), BASE, "anilist")
check(s.expires_in == 1800 and s.interval == 2, "server values clamped")
fails(function() Relay.start(M.http({}), BASE, "kitsu") end, "not available", "other trackers refused")
fails(function() Relay.start(M.http({ { url = "/start", code = 503,
    body = { status = "error", message = "AniList login is not set up on this server." } } }), BASE, "anilist")
end, "not set up on this server", "relay message shown")
fails(function() Relay.start(M.http({ { url = "/start", code = 429, body = { message = "Too many logins from here. Try again later." } } }), BASE, "anilist")
end, "Too many logins", "rate limit message shown")
fails(function() Relay.start(M.http({ { url = "/start", body = "<html>proxy error</html>" } }), BASE, "anilist")
end, "invalid answer", "non-JSON answer")
fails(function() Relay.start(M.http({ { url = "/start", body = { id = "bad id!", code = "A", url = "u" } } }), BASE, "anilist")
end, "invalid answer", "malformed session refused")
fails(function() Relay.start(M.http({ { url = "/start", fail = "HTTPS connection or timeout failed; check Wi-Fi" } }), BASE, "anilist")
end, "check Wi%-Fi", "network error is readable")
local local_http = M.http({ { url = "http://127.0.0.1:18095/x/start", check = function(req)
    check(req.allow_http == true, "local test relay may use http")
end, body = { id = SID, code = "A", url = "u" } } })
Relay.start(local_http, "http://127.0.0.1:18095/x", "anilist")

-- ------------------------------------------------------------------ poll
local function poll(body, code)
    return { url = BASE .. "/poll", method = "POST", code = code, body = body, check = function(_, b)
        check(b.id == SID, "poll sends the session id")
    end }
end
s = { id = SID, expires_in = 600, interval = 3, deadline = M.NOW + 605 }
check(Relay.poll(M.http({ poll({ status = "pending", opened = true }) }), BASE, s).opened == true, "pending, opened")
check(Relay.poll(M.http({ poll({ status = "whatever" }) }), BASE, s).status == "expired", "unknown status = expired")
fails(function() Relay.poll(M.http({ poll({ status = "done" }) }), BASE, s) end, "no token", "done without token")

-- ------------------------------------------------------------------ wait
local clock = M.NOW
local slept = 0
local function opts(extra)
    local o = { sleep = function(n) slept = slept + n; clock = clock + n end, now = function() return clock end }
    for k, v in pairs(extra or {}) do o[k] = v end
    return o
end
http = M.http({ poll({ status = "pending", opened = false }), poll({ status = "pending", opened = true }),
    poll({ status = "done", provider = "anilist", access_token = "TOKEN-XYZ" }) })
local done = Relay.wait(http, BASE, s, opts())
check(done.status == "done" and done.access_token == "TOKEN-XYZ" and slept == 9, "polls every interval until done")
http:done()
-- rounds: give the UI the latest pending state after max_seconds
clock, s.deadline = M.NOW, M.NOW + 605
http = M.http({ poll({ status = "pending", opened = false }), poll({ status = "pending", opened = true }),
    poll({ status = "pending", opened = true }) })
local r = Relay.wait(http, BASE, s, opts({ max_seconds = 9 }))
check(r.status == "pending" and r.opened == true, "a round returns the latest pending answer")
http:done()
fails(function() Relay.wait(M.http({ poll({ status = "expired" }) }), BASE, s, opts()) end, "expired", "expired session")
fails(function() Relay.wait(M.http({ poll({ status = "error", message = "The login was cancelled on AniList." }) }), BASE, s, opts())
end, "cancelled on AniList", "provider failure message reaches the UI")
-- the deadline ends the wait even if the server keeps answering pending
clock, s.deadline = M.NOW, M.NOW + 5
fails(function() Relay.wait(M.http({ poll({ status = "pending" }), poll({ status = "pending" }) }), BASE, s, opts()) end,
    "expired", "local deadline")
-- network hiccups are retried
clock, s.deadline = M.NOW, M.NOW + 605
http = M.http({ { url = "/poll", fail = "HTTPS connection or timeout failed; check Wi-Fi" }, { url = "/poll", code = 500, body = "x" },
    poll({ status = "done", access_token = "T2" }) })
check(Relay.wait(http, BASE, s, opts()).access_token == "T2", "failed polls are retried")
local script = {}
for i = 1, 10 do script[i] = { url = "/poll", fail = "HTTPS connection or timeout failed; check Wi-Fi" } end
fails(function() Relay.wait(M.http(script), BASE, s, opts()) end, "check Wi%-Fi", "ten failures in a row give up")

-- ---------------------------------------------------------------- finish
local token = "eyJhbGciOiJSUzI1NiJ9.eyJleHAiOjE5MDAwMDAwMDB9.c2lnbmF0dXJlX2RhdGFfaGVyZQ"
http = M.http({ { url = "https://graphql.anilist.co", method = "POST", check = function(req)
    check(req.headers.Authorization == "Bearer " .. token, "AniList: token checked with Viewer")
end, body = { data = { Viewer = { id = 7, name = "reader", mediaListOptions = { scoreFormat = "POINT_10" } } } } } })
local creds = Relay.finish(http, AniList, { status = "done", access_token = token, expires_in = 31536000 })
check(creds.token == token and creds.username == "reader" and creds.score_format == "POINT_10" and creds.via_relay, "AniList creds like a manual login")
check(creds.expires == 1900000000 and AniList.isLoggedIn(creds), "AniList expiry from the token")
fails(function() Relay.finish(M.http({ { url = "graphql", code = 401, body = { errors = { { status = 401, message = "Invalid token" } } } } }),
    AniList, { access_token = token }) end, "rejected", "AniList refuses a bad token")

http = M.http({ { url = "https://api.myanimelist.net/v2/users/@me", check = function(req)
    check(req.headers.Authorization == "Bearer MAL-AT", "MAL: token checked with users/@me")
end, body = { id = 5, name = "malreader" } } })
creds = Relay.finish(http, MAL, { status = "done", access_token = "MAL-AT", refresh_token = "MAL-RT",
    expires_in = 2678400, client_id = "0123456789abcdef0123456789abcdef" })
check(creds.token == "MAL-AT" and creds.refresh_token == "MAL-RT" and creds.expires == M.NOW + 2678400, "MAL tokens stored")
check(creds.client_id == "0123456789abcdef0123456789abcdef" and creds.username == "malreader" and creds.via_relay, "MAL keeps the relay's client id")
-- renewing works on the device with that client id alone
http = M.http({ { url = "https://myanimelist.net/v1/oauth2/token", check = function(_, body)
    check(body.grant_type == "refresh_token" and body.refresh_token == "MAL-RT"
        and body.client_id == "0123456789abcdef0123456789abcdef" and body.client_secret == nil, "MAL refresh with the relay's client id")
end, body = { access_token = "MAL-AT2", refresh_token = "MAL-RT2", expires_in = 2678400 } } })
MAL.refresh(http, creds)
check(creds.token == "MAL-AT2" and creds.refresh_token == "MAL-RT2", "MAL token renewed")
fails(function() Relay.finish(M.http({}), MAL, { access_token = "x", client_id = "bad id" }) end, "Client ID", "MAL needs a client id")

print("trackers_relay: " .. M.count .. " checks passed")
