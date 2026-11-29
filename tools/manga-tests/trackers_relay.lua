-- Phone login relay client (trackers/relay.lua), mocked HTTP. Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin, C = M.setup(repo)
local Relay = dofile(plugin .. "trackers/relay.lua")
local AniList = dofile(plugin .. "trackers/anilist.lua")
local MAL = dofile(plugin .. "trackers/myanimelist.lua")
local Shiki = dofile(plugin .. "trackers/shikimori.lua")
local Bangumi = dofile(plugin .. "trackers/bangumi.lua")
local Kitsu = dofile(plugin .. "trackers/kitsu.lua")
local MU = dofile(plugin .. "trackers/mangaupdates.lua")
local check, fails = M.check, M.fails
local BASE = "https://login.example.org/api/komahon/login"
local SID = string.rep("S", 40)

-- ---------------------------------------------------------------- config
for _, id in ipairs({ "anilist", "mal", "shikimori", "bangumi", "kitsu", "mangaupdates" }) do
    check(Relay.supports(id), "phone login for " .. id)
end
check(not Relay.supports("nosuch"), "unknown trackers: no phone login")
check(Relay.KIND.kitsu == "password" and Relay.KIND.mangaupdates == "password" and Relay.KIND.anilist == nil,
    "Kitsu and MangaUpdates use the relay's login form")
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
fails(function() Relay.start(M.http({}), BASE, "nosuch") end, "not available", "unknown trackers refused")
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

check(Relay.finish(M.http({ { url = "users/@me", body = { id = 5, name = "m" } } }), MAL,
    { access_token = "A", client_id = "0123456789abcdef0123456789abcdef" }, BASE).relay_url == nil,
    "no relay address kept when the device renews by itself")

-- MAL whose server app has a secret: renewed through the relay
creds = Relay.finish(M.http({ { url = "users/@me", body = { id = 5, name = "m" } } }), MAL,
    { access_token = "A", refresh_token = "R", relay_refresh = true }, BASE)
check(creds.relay_url == BASE and creds.client_id == nil, "MAL with server secret: relay keeps renewing")
MAL.refresh(M.http({ { url = BASE .. "/refresh", method = "POST", check = function(_, b)
    check(b.provider == "mal" and b.refresh_token == "R", "MAL renewal through the relay")
end, body = { status = "ok", access_token = "A2", refresh_token = "R2", expires_in = 100 } } }), creds)
check(creds.token == "A2" and creds.refresh_token == "R2" and creds.expires == M.NOW + 100, "MAL tokens renewed by the relay")

-- Shikimori: the relay's app, renewals through the relay (needs its secret)
http = M.http({ { url = "https://shikimori.io/api/graphql", check = function(req)
    check(req.headers.Authorization == "Bearer SHIKI-AT" and req.user_agent == "KomaHon", "Shikimori: app name as User-Agent")
end, body = { data = { currentUser = { id = "31", nickname = "shiki-reader" } } } } })
creds = Relay.finish(http, Shiki, { access_token = "SHIKI-AT", refresh_token = "SHIKI-RT", expires_in = 86400,
    created_at = M.NOW - 100, app_name = "KomaHon", relay_refresh = true }, BASE)
check(creds.username == "shiki-reader" and creds.user_id == "31" and creds.expires == M.NOW - 100 + 86400
    and creds.relay_url == BASE and creds.client_secret == nil and creds.via_relay, "Shikimori login from relayed tokens")
Shiki.refresh(M.http({ { url = BASE .. "/refresh", check = function(_, b)
    check(b.provider == "shikimori" and b.refresh_token == "SHIKI-RT", "Shikimori renewal through the relay")
end, body = { status = "ok", access_token = "SHIKI-AT2", refresh_token = "SHIKI-RT2", expires_in = 86400, created_at = M.NOW } } }), creds)
check(creds.token == "SHIKI-AT2" and creds.refresh_token == "SHIKI-RT2" and creds.expires == M.NOW + 86400, "Shikimori renewed")
fails(function() Shiki.refresh(M.http({ { url = BASE .. "/refresh", code = 401,
    body = { status = "error", message = "login expired; log in again" } } }), creds) end, "log in again", "refused renewal")
check(creds.token == nil and creds.refresh_token == nil, "refused renewal clears the login")

-- Bangumi: a week-long OAuth token, renewed through the relay before it runs out
http = M.http({ { url = "https://api.bgm.tv/v0/me", body = { id = 8, username = "bgm-reader", nickname = "B" } } })
creds = Relay.finish(http, Bangumi, { access_token = "BGM-AT", refresh_token = "BGM-RT", expires_in = 604800,
    relay_refresh = true }, BASE)
check(creds.username == "bgm-reader" and creds.expires == M.NOW + 604800 and creds.relay_url == BASE, "Bangumi login from relayed tokens")
creds.expires = M.NOW + 60
http = M.http({
    { url = BASE .. "/refresh", check = function(_, b) check(b.provider == "bangumi" and b.refresh_token == "BGM-RT", "Bangumi renewal request") end,
      body = { status = "ok", access_token = "BGM-AT2", refresh_token = "BGM-RT2", expires_in = 604800 } },
    { url = "https://api.bgm.tv/v0/users/bgm-reader/collections/42", check = function(req)
        check(req.headers.Authorization == "Bearer BGM-AT2", "the call after renewal uses the new token")
    end, code = 404, body = {} },
})
Bangumi.get(http, creds, 42)
http:done()
check(creds.token == "BGM-AT2" and creds.expires == M.NOW + 604800, "Bangumi renewed before expiry")
local personal = { token = "personal-token-0123456789", username = "u", expires = M.NOW - 1 }
fails(function() Bangumi.get(M.http({}), personal, 42) end, "create a new one", "personal tokens still just expire")

-- Kitsu and MangaUpdates: tokens from the relay's login form
http = M.http({ { url = "kitsu", check = function(req)
    check(req.headers.Authorization == "Bearer KITSU-AT", "Kitsu: account read with the relayed token")
end, body = { data = { currentAccount = { id = "9", ratingSystem = "REGULAR", profile = { id = "9", name = "kitsu-reader" } } } } } })
creds = Relay.finish(http, Kitsu, { access_token = "KITSU-AT", refresh_token = "KITSU-RT", expires_in = 2592000, created_at = M.NOW }, BASE)
check(creds.username == "kitsu-reader" and creds.refresh_token == "KITSU-RT" and creds.relay_url == nil and creds.password == nil,
    "Kitsu login from relayed tokens (renews with the public client)")
http = M.http({ { url = "https://api.mangaupdates.com/v1/account/profile", check = function(req)
    check(req.headers.Authorization == "Bearer MU-SESSION", "MangaUpdates: profile with the relayed session")
end, body = { username = "mu-reader" } } })
creds = Relay.finish(http, MU, { access_token = "MU-SESSION", user_id = 777 }, BASE)
check(creds.token == "MU-SESSION" and creds.user_id == 777 and creds.username == "mu-reader" and MU.isLoggedIn(creds),
    "MangaUpdates login from the relayed session token")

print("trackers_relay: " .. M.count .. " checks passed")
