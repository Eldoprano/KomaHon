-- Deterministic MangaUpdates tracker tests (mocked HTTP). Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin = M.setup(repo)
local T = dofile(plugin .. "trackers/mangaupdates.lua")
local check, fails = M.check, M.fails
local SID = 23606352927 -- real-sized ID (> 2^31)

check(T.id == "mangaupdates" and T.login_kind == "password" and #T.statuses == 5, "interface")
check(T.score_format.step == 0.1 and T.score_format.max == 10 and not T.supports.dates, "score/dates support")
check(T.url(SID) == "https://www.mangaupdates.com/series/auem2hr", "base-36 series URL")

-- login: PUT /account/login JSON, session token, profile
local http = M.http({
    { url = "https://api.mangaupdates.com/v1/account/login", method = "PUT", check = function(req, body)
        check(req.headers["Content-Type"] == "application/json" and body.username == "mu" and body.password == "pw!", "login body")
    end, body = { status = "success", reason = "ok", context = { session_token = "SESS", uid = 123 } } },
    { url = "/v1/account/profile", check = function(req) check(req.headers.Authorization == "Bearer SESS", "profile auth") end,
      body = { user_id = 123, username = "MUreader" } },
})
local creds = T.login(http, {}, { username = "mu", password = "pw!" })
check(creds.token == "SESS" and creds.user_id == 123 and creds.username == "MUreader", "creds")
for _, v in pairs(creds) do check(v ~= "pw!", "password not stored") end
http = M.http({ { code = 401, body = { status = "exception", reason = "Bad password pw!" } } })
local err = fails(function() T.login(http, {}, { username = "mu", password = "pw!" }) end, "wrong username or password", "bad login")
M.no_secret(err, "pw!", "login error")

-- search: POST JSON with filter_types; record parsing; large ids
http = M.http({ { url = "/v1/series/search", method = "POST", check = function(req, body)
    check(body.search == "Yotsuba" and body.filter_types[1] == "drama cd" and body.filter_types[2] == "novel", "search body")
    check(req.headers.Authorization == nil, "public search")
end, body = '{"total_hits":1,"page":1,"per_page":25,"results":[{"record":{"series_id":23606352927,"title":"Yotsuba to!",'
    .. '"url":"https:\\/\\/www.mangaupdates.com\\/series\\/auem2hr\\/yotsuba-to","description":"From &quot;Yen&quot;<br>Press",'
    .. '"image":{"url":{"original":"https:\\/\\/cdn\\/i.png","thumb":"t.png"}},"type":"Manga","year":"2003",'
    .. '"bayesian_rating":8.77},"hit_title":"Yotsuba to!"}]}' } })
local r = T.search(http, nil, "Yotsuba")
check(#r == 1 and r[1].remote_id == SID and r[1].title == "Yotsuba to!", "search parse (large id)")
check(r[1].cover_url == "https://cdn/i.png" and r[1].start_year == 2003 and r[1].format == "Manga", "fields")
check(r[1].summary == 'From "Yen"\nPress' and r[1].url:find("auem2hr"), "summary + url")
http = M.http({ { url = "/v1/series/23606352927", body = { series_id = SID, title = "Y" } } })
check(T.search(http, nil, "id:auem2hr")[1].remote_id == SID, "id: base-36 lookup")
http = M.http({ { code = 404 } })
check(#T.search(http, nil, "id:123") == 0, "id: miss")

-- get: 404 -> nil; list id mapping; rating fetched
creds = { token = "SESS" }
http = M.http({ { url = "/v1/lists/series/23606352927", code = 404 } })
check(T.get(http, creds, SID) == nil, "not on list")
for list_id, key in pairs({ [0] = "reading", [1] = "plan_to_read", [2] = "completed", [3] = "dropped", [4] = "on_hold" }) do
    http = M.http({
        { url = "/v1/lists/series/23606352927", body = { series = { id = SID }, list_id = list_id, status = { chapter = 12, volume = 2 } } },
        { url = "/v1/series/23606352927/rating", body = { rating = 8.5 } },
    })
    local state = T.get(http, creds, SID)
    check(state.status == key and state.progress == 12 and state.score == 8.5, "list " .. list_id .. " -> " .. key)
end
http = M.http({ { body = { list_id = 101, status = { chapter = 3 } } }, { code = 404 } })
local state = T.get(http, creds, SID)
check(state.status == "reading" and state.list_id == 101 and state.score == 0, "custom list + no rating")

-- update existing: POST /lists/series/update, keeps custom list unless status given
http = M.http({ { url = "/v1/lists/series/update", method = "POST", check = function(_, body)
    check(body[1].series.id == SID and body[1].list_id == 101 and body[1].status.chapter == 4, "update body (custom list kept)")
end, body = { status = "success" } } })
state = T.update(http, creds, SID, { progress = 4 }, { status = "reading", list_id = 101, progress = 3, score = 0 })
check(state.progress == 4 and state.list_id == 101, "updated")
http = M.http({
    { url = "/v1/lists/series/update", check = function(_, body) check(body[1].list_id == 2 and body[1].status.chapter == 3, "status change") end,
      body = { status = "success" } },
    { url = "/v1/series/23606352927/rating", method = "PUT", check = function(_, body) check(body.rating == 7.3, "rating PUT") end,
      body = { status = "success" } },
})
state = T.update(http, creds, SID, { status = "completed", score = 7.3 }, { status = "reading", list_id = 0, progress = 3 })
check(state.status == "completed" and state.score == 7.3 and state.list_id == 2, "status + score")
http = M.http({ { url = "/rating", method = "DELETE", code = 204 } })
check(T.update(http, creds, SID, { score = 0 }, { status = "reading", list_id = 0 }).score == 0, "score 0 deletes rating")
fails(function() T.update(M.http({}), creds, SID, { score = 0.5 }, { status = "reading" }) end, "1.0%-10.0", "score below 1")

-- add when missing
http = M.http({
    { url = "/v1/lists/series/23606352927", code = 404 },
    { url = "/v1/lists/series", method = "POST", check = function(req, body)
        check(req.url == "https://api.mangaupdates.com/v1/lists/series", "add endpoint")
        check(body[1].series.id == SID and body[1].list_id == 0 and body[1].status.chapter == 1, "add body")
        check(req.body:find('"id":23606352927', 1, true), "large id encoded as integer")
    end, body = { status = "success" } },
})
state = T.update(http, creds, SID, { progress = 1 })
check(state.status == "reading" and state.progress == 1, "added")
http = M.http({ { body = { status = "exception", reason = "x" } } })
fails(function() T.update(http, creds, SID, { progress = 2 }, { status = "reading", list_id = 0 }) end, "rejected", "API exception")

-- remove + logout
http = M.http({ { url = "/v1/lists/series/delete", method = "POST", check = function(_, body) check(body[1] == SID, "delete body") end,
    body = { status = "success" } } })
check(T.remove(http, creds, SID), "removed")
http = M.http({ { url = "/v1/account/logout", method = "DELETE" } })
check(T.logout(http, creds), "logout")
fails(function() T.get(M.http({}), {}, SID) end, "not logged in", "requires login")

print("MangaUpdates tracker tests passed: " .. M.count .. " checks")
