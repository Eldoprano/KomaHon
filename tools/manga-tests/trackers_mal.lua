-- Deterministic MyAnimeList tracker tests (mocked HTTP). Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin = M.setup(repo)
local T = dofile(plugin .. "trackers/myanimelist.lua")
local check, fails = M.check, M.fails

check(T.id == "mal" and T.login_kind == "oauth_pkce_code_paste" and #T.statuses == 6, "interface")
check(T.score_format.max == 10 and T.score_format.step == 1, "0-10 score")

-- PKCE login URL: verifier stored in cfg, plain challenge, state
local cfg = { client_id = "abcdef0123456789" }
fails(function() T.loginUrl({}) end, "Client ID", "client id required")
local url = T.loginUrl(cfg)
check(#cfg.pkce_verifier == 64 and cfg.pkce_verifier:match("^[%w%-%._~]+$"), "verifier is RFC 7636 unreserved, 64 chars")
check(url:find("^https://myanimelist.net/v1/oauth2/authorize%?"), "authorize endpoint")
check(url:find("code_challenge=" .. cfg.pkce_verifier, 1, true) and url:find("code_challenge_method=plain", 1, true), "plain PKCE")
check(url:find("client_id=abcdef0123456789", 1, true) and url:find("response_type=code", 1, true), "client + code flow")
check(url:find("state=" .. cfg.pkce_state, 1, true), "state included")

-- verifier reused while young (screen rebuilds / restart after USB), renewed when old
local again = T.loginUrl(cfg)
check(again == url, "same URL while the verifier is fresh")
local old_verifier = cfg.pkce_verifier
M.C.random_source = function(n) return string.rep("\9", n) end
local saved_now = M.NOW
M.NOW = M.NOW + 3601
check(T.loginUrl(cfg) ~= url and cfg.pkce_verifier ~= old_verifier, "new verifier after an hour")
M.NOW = saved_now
local cfg2 = { client_id = "abcdef0123456789", pkce_verifier = cfg.pkce_verifier, pkce_state = cfg.pkce_state,
    pkce_created = cfg.pkce_created, pkce_client = "abcdef0123456789" }
check(T.loginUrl({ client_id = "other-client-id", pkce_verifier = "x", pkce_created = M.NOW, pkce_client = "abcdef0123456789" })
    :find("client_id=other%-client%-id"), "different client gets a new verifier")
url = T.loginUrl(cfg2)
cfg = cfg2

-- login: exchange code from redirect URL, state verified, verifier consumed
fails(function() T.login(M.http({}), { client_id = "abcdef0123456789" }, "code") end, "login URL first", "needs verifier")
fails(function() T.login(M.http({}), cfg, "http://localhost/?code=defcode1234567&state=WRONG") end, "older login", "state mismatch")
local verifier = cfg.pkce_verifier
local http = M.http({
    { url = "https://myanimelist.net/v1/oauth2/token", method = "POST", check = function(req, body)
        check(req.headers["Content-Type"] == "application/x-www-form-urlencoded", "form encoded")
        check(body.grant_type == "authorization_code" and body.code == "def50200abc" and body.code_verifier == verifier, "code exchange fields")
        check(body.client_id == "abcdef0123456789" and body.client_secret == nil, "public client, no secret")
        check(req.headers.Authorization == nil, "no auth header on token exchange")
        check(req.user_agent == nil, "MAL keeps http.lua default User-Agent")
    end, body = { token_type = "Bearer", expires_in = 2678400, access_token = "AT1", refresh_token = "RT1" } },
    { url = "https://api.myanimelist.net/v2/users/@me", check = function(req)
        check(req.headers.Authorization == "Bearer AT1", "profile uses access token")
    end, body = { id = 5, name = "malreader" } },
})
local creds = T.login(http, cfg, "http://localhost/?code=def50200abc&state=" .. cfg.pkce_state)
check(creds.token == "AT1" and creds.refresh_token == "RT1" and creds.expires == M.NOW + 2678400, "tokens stored")
check(creds.username == "malreader" and creds.client_id == "abcdef0123456789", "username + client id")
check(cfg.pkce_verifier == nil and creds.pkce_verifier == nil, "verifier consumed")
http:done()

-- UI-style table input; verifier from input when cfg lost it; id:secret field
http = M.http({
    { check = function(_, body)
        check(body.code == "def50200xyz" and body.code_verifier == "V" .. string.rep("v", 50), "verifier from input table")
        check(body.client_id == "webclient123" and body.client_secret == "websecret", "id:secret split for web apps")
    end, body = { access_token = "AT2", refresh_token = "RT2", expires_in = 10 } },
    { body = { name = "u2" } },
})
local creds2 = T.login(http, { client_id = "webclient123:websecret" },
    { token = "http://localhost/?code=def50200xyz&state=any", code = "http://localhost/?code=def50200xyz&state=any",
      verifier = "V" .. string.rep("v", 50) })
check(creds2.token == "AT2" and creds2.username == "u2", "table input login")

-- failed exchange does not leak code
cfg = { client_id = "abcdef0123456789", client_secret = "SECRET" }
T.loginUrl(cfg)
http = M.http({ { code = 400, check = function(_, body) check(body.client_secret == "SECRET", "secret sent when configured") end } })
local err = fails(function() T.login(http, cfg, "def50200SECRETCODE") end, "HTTP 400", "bad code")
M.no_secret(err, "SECRETCODE", "token exchange error")

-- search: logged out uses X-MAL-CLIENT-ID; 64-char cap; novels filtered
http = M.http({ { url = "https://api.myanimelist.net/v2/manga?", check = function(req)
    check(req.headers["X-MAL-CLIENT-ID"] == "abcdef0123456789" and req.headers.Authorization == nil, "public client header")
    local q = M.form_decode(req.url:match("%?(.*)$")).q
    check(#q == 64, "query capped to 64 chars")
    check(req.url:find("nsfw=true", 1, true) and req.url:find("fields=", 1, true), "search params")
end, body = { data = {
    { node = { id = 104, title = "Yotsuba to!", main_picture = { medium = "m.jpg", large = "l.jpg" },
        num_chapters = 0, status = "currently_publishing", media_type = "manga", start_date = "2003-03-21",
        synopsis = "Text" } },
    { node = { id = 105, title = "LN", media_type = "light_novel" } },
    { node = { id = 106, title = "Done", num_chapters = 20, status = "finished", media_type = "one_shot" } },
}, paging = {} } } })
local r = T.search(http, { client_id = "abcdef0123456789" }, string.rep("y", 80))
check(#r == 2 and r[1].remote_id == 104 and r[1].cover_url == "l.jpg" and r[1].total_chapters == nil, "search parse")
check(r[1].publishing_status == "currently publishing" and r[1].start_year == 2003 and r[1].format == "manga", "search fields")
check(r[2].total_chapters == 20 and r[2].format == "one shot" and r[2].url == "https://myanimelist.net/manga/106", "search 2")
fails(function() T.search(M.http({}), nil, "x") end, "Client ID", "search needs client id or login")
http = M.http({ { url = "/v2/manga/104?fields=", check = function(req) check(req.headers.Authorization == "Bearer AT1", "logged in search uses token") end,
    body = { id = 104, title = "Yotsuba to!" } } })
check(T.search(http, creds, "id:104")[1].remote_id == 104, "id: lookup")

-- get: status mapping incl. rereading
http = M.http({ { url = "/v2/manga/104?fields=num_chapters%2Cmy_list_status%7Bstart_date%2Cfinish_date%7D",
    body = { id = 104, num_chapters = 50 } } })
local state, info = T.get(http, creds, 104)
check(state == nil and info.total_chapters == 50, "absent -> nil")
local map = { reading = "reading", completed = "completed", on_hold = "on_hold", dropped = "dropped", plan_to_read = "plan_to_read" }
for api, key in pairs(map) do
    http = M.http({ { body = { id = 104, num_chapters = 50, my_list_status = { status = api, is_rereading = false,
        num_chapters_read = 7, score = 8, start_date = "2025-01-02", updated_at = "x" } } } })
    state = T.get(http, creds, 104)
    check(state.status == key and state.progress == 7 and state.score == 8 and state.start_date == "2025-01-02", "status " .. api)
    check(state.total_chapters == 50 and state.finish_date == nil, "total + no finish date")
end
http = M.http({ { body = { id = 1, my_list_status = { status = "reading", is_rereading = true, num_chapters_read = 2, score = 0 } } } })
check(T.get(http, creds, 1).status == "rereading", "is_rereading -> rereading")

-- update: PUT form, rereading flag, dates, only given fields
http = M.http({ { url = "/v2/manga/104/my_list_status", method = "PUT", check = function(req, body)
    check(req.headers.Authorization == "Bearer AT1", "auth")
    check(body.status == "reading" and body.is_rereading == "true" and body.num_chapters_read == "12", "rereading form")
    check(body.score == "7" and body.start_date == "2026-03-15" and body.finish_date == "", "score + dates (cleared)")
end, body = { status = "reading", is_rereading = true, num_chapters_read = 12, score = 7, start_date = "2026-03-15" } } })
state = T.update(http, creds, 104, { status = "rereading", progress = 12, score = 7, start_date = "2026-03-15",
    finish_date = false }, { status = "reading", progress = 11, total_chapters = 50 })
check(state.status == "rereading" and state.progress == 12 and state.total_chapters == 50, "update result")
http = M.http({ { check = function(_, body)
    check(body.status == nil and body.is_rereading == nil and body.num_chapters_read == "13", "progress-only update")
end, body = { status = "reading", is_rereading = false, num_chapters_read = 13, score = 0 } } })
T.update(http, creds, 104, { progress = 13 }, { status = "reading", progress = 12 })
-- add when missing: read first then PUT with default status
http = M.http({ { body = { id = 104, num_chapters = 3 } },
    { method = "PUT", check = function(_, body) check(body.status == "plan_to_read", "default plan to read") end,
      body = { status = "plan_to_read", num_chapters_read = 0, score = 0, is_rereading = false } } })
state = T.update(http, creds, 104, {})
check(state.status == "plan_to_read" and state.total_chapters == 3, "added + total kept")
-- unapproved title
http = M.http({ { code = 400, body = '{"message":"Invalid content","error":"invalid_content"}' } })
fails(function() T.update(http, creds, 104, { progress = 1 }, { status = "reading" }) end, "waiting for approval", "invalid_content")
for _, bad in ipairs({ { progress = -2 }, { score = 7.5 + 4 }, { status = "x" }, { finish_date = "2026-13-01" } }) do
    http = M.http({})
    fails(function() T.update(http, creds, 104, bad, { status = "reading" }) end, nil, "invalid change")
    check(#http.calls == 0, "no request")
end

-- refresh: proactive near expiry, and once on 401
local near = { client_id = "abcdef0123456789", token = "OLD", refresh_token = "RT", expires = M.NOW + 60 }
http = M.http({
    { url = "/v1/oauth2/token", check = function(_, body)
        check(body.grant_type == "refresh_token" and body.refresh_token == "RT" and body.client_id == "abcdef0123456789", "refresh form")
    end, body = { access_token = "NEW", refresh_token = "RT2", expires_in = 100 } },
    { check = function(req) check(req.headers.Authorization == "Bearer NEW", "new token used") end, body = { id = 1 } },
})
T.get(http, near, 1)
check(near.token == "NEW" and near.refresh_token == "RT2" and near.expires == M.NOW + 100, "refreshed in place")
local stale = { client_id = "abcdef0123456789", token = "OLD", refresh_token = "RT", expires = M.NOW + 86400 * 10 }
http = M.http({ { code = 401 }, { url = "/oauth2/token", body = { access_token = "NEW2", expires_in = 100 } },
    { check = function(req) check(req.headers.Authorization == "Bearer NEW2", "retried with new token") end, body = { id = 1 } } })
T.get(http, stale, 1)
check(stale.token == "NEW2" and stale.refresh_token == "RT", "401 -> refresh -> retry")
local dead = { client_id = "abcdef0123456789", token = "OLD", refresh_token = "RT", expires = M.NOW - 5 }
http = M.http({ { code = 401 } })
fails(function() T.get(http, dead, 1) end, "log in again", "refresh rejected")
check(dead.token == nil, "dead tokens dropped")

-- remove
http = M.http({ { url = "/v2/manga/104/my_list_status", method = "DELETE", code = 404 } })
check(T.remove(http, creds, 104) == true, "remove tolerates 404")

print("MyAnimeList tracker tests passed: " .. M.count .. " checks")
