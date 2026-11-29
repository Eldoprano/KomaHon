-- Deterministic AniList tracker tests (mocked HTTP). Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin = M.setup(repo)
local T = dofile(plugin .. "trackers/anilist.lua")
local check, fails = M.check, M.fails

local TOKEN = "aaaaaaaaaaaaaaaaaaaa.eyJleHAiOjE4MDAwMDAwMDB9.signature_part"
local creds = { token = TOKEN, score_format = "POINT_10_DECIMAL", user_id = 7 }

-- interface
check(T.id == "anilist" and T.login_kind == "token_paste" and #T.statuses == 6, "interface fields")
check(type(T.login_help) == "string" and T.login_help:find("anilist.co/settings/developer"), "login help")

-- loginUrl
check(T.loginUrl({ client_id = "12345" }) == "https://anilist.co/api/v2/oauth/authorize?client_id=12345&response_type=token",
    "implicit grant URL")
fails(function() T.loginUrl({}) end, "client ID", "loginUrl needs client id")

-- login: token from URL fragment, JWT exp, score format
local http = M.http({ { url = "graphql.anilist.co", method = "POST", check = function(req, body)
    check(req.headers.Authorization == "Bearer " .. TOKEN, "login uses bearer token")
    check(body.query:find("scoreFormat"), "viewer query asks for scoreFormat")
end, body = { data = { Viewer = { id = 7, name = "Reader", mediaListOptions = { scoreFormat = "POINT_5" } } } } } })
local c = T.login(http, { client_id = "12345" }, "https://anilist.co/api/v2/oauth/pin#access_token=" .. TOKEN .. "&token_type=Bearer&expires_in=31536000")
check(c.token == TOKEN and c.username == "Reader" and c.user_id == 7, "login creds")
check(c.score_format == "POINT_5" and c.client_id == "12345", "login score format + client id kept")
check(c.expires == 1800000000, "JWT exp parsed")
http:done()
-- UI passes { token = text, code = text, verifier = ... }
http = M.http({ { body = { data = { Viewer = { id = 8, name = "UI", mediaListOptions = M.C.NULL } } } } })
c = T.login(http, { client_id = "1" }, { token = TOKEN, code = TOKEN })
check(c.token == TOKEN and c.score_format == "POINT_10_DECIMAL", "table input + default score format")
check(type(T.score_format) == "function" and T.score_format(c).step == 0.1 and T.score_format({ score_format = "POINT_5" }).max == 5,
    "score_format(creds) follows the user setting")
check(T.score_format({ score_format = "POINT_3" }).step == 1 and T.score_format({ score_format = "POINT_3" }).max == 3, "smiley step")
check(T.needs_client_id == true, "needs client id")
http = M.http({})
fails(function() T.login(http, {}, "short") end, "access token", "reject non-token input")
fails(function() T.login(http, {}, "Bearer " .. TOKEN .. "\nInjected: x") end, nil, "reject header injection")
check(#http.calls == 0, "no request for invalid token input")

-- login errors never echo secrets
http = M.http({ { code = 400, body = { errors = { { message = "Invalid token " .. TOKEN, status = 400 } }, data = { Viewer = M.C.NULL } } } })
local err = fails(function() T.login(http, {}, TOKEN) end, "log in again", "invalid token classified")
M.no_secret(err, TOKEN, "GraphQL error message")
http = M.http({ { fail = "socket error: Authorization: Bearer " .. TOKEN } })
err = fails(function() T.login(http, {}, TOKEN) end, "network request failed", "transport error sanitised")
M.no_secret(err, TOKEN, "transport error")
http = M.http({ { code = 503 } })
err = fails(function() T.get(http, creds, 42) end, "HTTP 503 from graphql.anilist.co", "HTTP code kept")

-- score conversions (Mihon indexToScore / displayScore)
local cases = {
    { "POINT_100", 73, 73 }, { "POINT_10", 7, 70 }, { "POINT_10_DECIMAL", 7.5, 75 },
    { "POINT_5", 1, 10 }, { "POINT_5", 3, 50 }, { "POINT_5", 5, 90 },
    { "POINT_3", 1, 35 }, { "POINT_3", 2, 60 }, { "POINT_3", 3, 85 },
}
for _, case in ipairs(cases) do
    check(T.toRaw(case[1], case[2]) == case[3], case[1] .. " " .. case[2] .. " -> raw " .. case[3])
    check(T.fromRaw(case[1], case[3]) == case[2], case[1] .. " raw " .. case[3] .. " -> " .. case[2])
end
check(T.fromRaw("POINT_5", 0) == 0 and T.toRaw("POINT_3", 0) == 0, "zero means no score")
check(T.fromRaw("POINT_3", 20) == 1 and T.fromRaw("POINT_3", 61) == 3, "smiley thresholds")
check(T.scoreFormat({ score_format = "POINT_100" }).max == 100, "100 point format")
check(T.scoreFormat({ score_format = "POINT_3" }).kind == "choice", "smiley format is a choice")
check(T.scoreFormat(nil).step == 0.1, "default POINT_10_DECIMAL")

-- search (public, no token), fields parsed
http = M.http({ { check = function(req, body)
    check(req.headers.Authorization == nil, "search without login sends no token")
    check(body.variables.search == "Yotsuba" and body.query:find("format_not_in: %[NOVEL%]"), "search query shape")
end, body = { data = { Page = { media = {
    { id = 30104, siteUrl = "https://anilist.co/manga/30104", title = { userPreferred = "Yotsuba to!" },
      coverImage = { large = "https://img/l.jpg" }, format = "MANGA", countryOfOrigin = "JP", status = "RELEASING",
      chapters = M.C.NULL, description = "Hello<br>world &amp; more", startDate = { year = 2003 } },
    { id = 5, title = { romaji = "Romaji" }, format = "MANGA", countryOfOrigin = "KR", chapters = 12 },
    { id = 6, title = {}, format = "ONE_SHOT", chapters = 1 },
} } } } } })
local r = T.search(http, nil, " Yotsuba ")
check(#r == 3 and r[1].remote_id == 30104 and r[1].title == "Yotsuba to!", "search result 1")
check(r[1].cover_url == "https://img/l.jpg" and r[1].total_chapters == nil and r[1].start_year == 2003, "search fields")
check(r[1].summary == "Hello\nworld & more" and r[1].publishing_status == "RELEASING", "summary html stripped")
check(r[2].title == "Romaji" and r[2].format == "Manhwa" and r[2].total_chapters == 12, "fallback title + manhwa")
check(r[3].format == "ONE-SHOT" and r[3].url == "https://anilist.co/manga/6", "format + url fallback")
http = M.http({ { check = function(_, body) check(body.variables.id == 99 and body.query:find("media%(id: %$id"), "id: search") end,
    body = { data = { Page = { media = { { id = 99, title = { english = "X" } } } } } } } })
check(T.search(http, nil, "id:99")[1].remote_id == 99, "id prefix search")
fails(function() T.search(M.http({}), nil, "   ") end, "enter a title", "empty query rejected")

-- get: absent / present, status mapping, dates, score in user format
http = M.http({ { body = { data = { Media = { id = 42, chapters = 100, mediaListEntry = M.C.NULL } } } } })
local state, info = T.get(http, creds, 42)
check(state == nil and info.total_chapters == 100, "absent entry -> nil + total")
for api, key in pairs({ CURRENT = "reading", COMPLETED = "completed", PAUSED = "on_hold", DROPPED = "dropped",
    PLANNING = "plan_to_read", REPEATING = "rereading" }) do
    http = M.http({ { body = { data = { Media = { id = 42, chapters = 100, mediaListEntry = {
        id = 900, status = api, progress = 10, score = 85, startedAt = { year = 2024, month = 1, day = 2 },
        completedAt = { year = M.C.NULL, month = M.C.NULL, day = M.C.NULL } } } } } } })
    state = T.get(http, creds, 42)
    check(state.status == key, "status " .. api .. " -> " .. key)
    check(state.library_id == 900 and state.progress == 10 and state.score == 8.5, "entry fields")
    check(state.start_date == "2024-01-02" and state.finish_date == nil and state.total_chapters == 100, "dates")
    check(T.STATUS_TO_API[key] == api, "status " .. key .. " -> " .. api)
end
fails(function() T.get(M.http({}), creds, 1.5) end, "invalid AniList manga ID", "fractional id rejected")
fails(function() T.get(M.http({}), {}, 42) end, "not logged in", "get requires login")
fails(function() T.get(M.http({}), { token = TOKEN, expires = M.NOW - 1 }, 42) end, "expired", "expired token")

-- update existing entry: by list id, only given fields, converted score, dates
http = M.http({ { check = function(req, body)
    check(body.query:find("SaveMediaListEntry%(id: %$id"), "update by list entry id")
    check(body.variables.id == 900 and body.variables.progress == 11 and body.variables.status == "COMPLETED", "update vars")
    check(body.variables.scoreRaw == 90 and body.variables.mediaId == nil, "score converted to raw")
    check(body.variables.completedAt.year == 2026 and body.variables.completedAt.day == 15, "fuzzy date")
    check(body.query:find("%$startedAt: FuzzyDateInput") and req.body:find('"startedAt":{[^}]*"year":null'), "date cleared with nulls")
end, body = { data = { SaveMediaListEntry = { id = 900, status = "COMPLETED", progress = 11, score = 90,
    completedAt = { year = 2026, month = 3, day = 15 }, media = { chapters = 11 } } } } } })
state = T.update(http, creds, 42, { progress = 11, status = "completed", score = 9, finish_date = "2026-03-15",
    start_date = false }, { library_id = 900, status = "reading", progress = 10 })
check(state.status == "completed" and state.progress == 11 and state.score == 9 and state.total_chapters == 11, "update result")
check(state.finish_date == "2026-03-15" and #http.calls == 1, "single request when current known")

-- update missing entry: read first, then add with mediaId and default status
http = M.http({
    { body = { data = { Media = { id = 42, chapters = M.C.NULL, mediaListEntry = M.C.NULL } } } },
    { check = function(_, body)
        check(body.variables.mediaId == 42 and body.variables.id == nil, "add by media id")
        check(body.variables.status == "CURRENT" and body.variables.progress == 3, "new entry reading")
    end, body = { data = { SaveMediaListEntry = { id = 901, status = "CURRENT", progress = 3, score = 0 } } } },
})
state = T.update(http, creds, 42, { progress = 3 })
check(state.library_id == 901 and state.status == "reading", "added")
http = M.http({
    { body = { data = { Media = { id = 42, mediaListEntry = M.C.NULL } } } },
    { check = function(_, body) check(body.variables.status == "PLANNING", "bind without progress -> planning") end,
      body = { data = { SaveMediaListEntry = { id = 902, status = "PLANNING", progress = 0 } } } },
})
check(T.update(http, creds, 42, {}).status == "plan_to_read", "plan to read default")

-- invalid changes rejected before any request
for _, bad in ipairs({ { progress = -1 }, { progress = 2.5 }, { status = "watching" }, { score = 11 },
    { start_date = "2026/01/01" } }) do
    http = M.http({})
    fails(function() T.update(http, creds, 42, bad, { library_id = 1 }) end, nil, "invalid change rejected")
    check(#http.calls == 0, "no request for invalid change")
end
-- unconfirmed progress is an error
http = M.http({ { body = { data = { SaveMediaListEntry = { id = 900, status = "CURRENT", progress = 4 } } } } })
fails(function() T.update(http, creds, 42, { progress = 5 }, { library_id = 900 }) end, "did not confirm", "unconfirmed")

-- remove
http = M.http({
    { body = { data = { Media = { id = 42, mediaListEntry = { id = 900, status = "CURRENT", progress = 1 } } } } },
    { check = function(_, body) check(body.variables.id == 900 and body.query:find("DeleteMediaListEntry"), "delete by entry id") end,
      body = { data = { DeleteMediaListEntry = { deleted = true } } } },
})
check(T.remove(http, creds, 42) == true, "removed")
http = M.http({ { body = { data = { Media = { id = 42, mediaListEntry = M.C.NULL } } } } })
check(T.remove(http, creds, 42) == true and #http.calls == 1, "remove absent is a no-op")

-- legacy module still loads and keeps its exported API for main.lua
local Legacy = dofile(plugin .. "anilist.lua")
check(type(Legacy.search) == "function" and type(Legacy.progress) == "function"
    and type(Legacy.sync) == "function" and type(Legacy.viewer) == "function", "legacy anilist.lua API intact")

print("AniList tracker tests passed: " .. M.count .. " checks")
