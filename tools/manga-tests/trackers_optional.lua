-- Deterministic tests for the optional Shikimori and Bangumi trackers.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin = M.setup(repo)
local S = dofile(plugin .. "trackers/shikimori.lua")
local B = dofile(plugin .. "trackers/bangumi.lua")
local check, fails = M.check, M.fails

-- ============================================================ Shikimori --
check(S.id == "shikimori" and S.login_kind == "oauth_code_paste" and #S.statuses == 6, "shikimori interface")
fails(function() S.loginUrl({ client_id = "id" }) end, "Client Secret", "needs id + secret")
local cfg = { client_id = "CID", client_secret = "CSECRET" }
local url = S.loginUrl(cfg)
check(url:find("^https://shikimori.io/oauth/authorize%?") and url:find("redirect_uri=urn%%3Aietf%%3Awg%%3Aoauth%%3A2.0%%3Aoob")
    and url:find("scope=user_rates", 1, true) and not url:find("CSECRET", 1, true), "oob authorize URL without secret")
local http = M.http({
    { url = "https://shikimori.io/oauth/token", check = function(req, body)
        check(body.grant_type == "authorization_code" and body.code == "abcdEFGH1234" and body.client_secret == "CSECRET", "code exchange")
        check(body.redirect_uri == "urn:ietf:wg:oauth:2.0:oob" and req.user_agent, "oob + user agent")
    end, body = { access_token = "SAT", refresh_token = "SRT", created_at = 100, expires_in = 86400 } },
    { url = "/api/graphql", check = function(req) check(req.headers.Authorization == "Bearer SAT", "currentUser auth") end,
      body = { data = { currentUser = { id = "42", nickname = "shiki" } } } },
})
local creds = S.login(http, { client_id = "CID:CSECRET" }, { code = " abcdEFGH1234 ", token = " abcdEFGH1234 " })
check(creds.token == "SAT" and creds.user_id == "42" and creds.username == "shiki" and creds.client_secret == "CSECRET", "login creds")
http = M.http({ { code = 400 } })
fails(function() S.login(http, cfg, "badcode123") end, "code rejected", "bad code")

http = M.http({ { check = function(_, body) check(body.variables.search == "Cello" and body.query:find('kind: "!light_novel,!novel"', 1, true), "search shape") end,
    body = { data = { mangas = { { id = "20862", name = "Cello Mellow", english = M.C.NULL, chapters = 7, kind = "manga",
        poster = { mainUrl = "p.webp" }, url = "https://shikimori.io/mangas/20862-cello-mellow", status = "released",
        airedOn = { year = 2008, date = "2008-07-22" }, description = "[b]Bold[/b] text" } } } } } })
local r = S.search(http, nil, "Cello")
check(r[1].remote_id == 20862 and r[1].title == "Cello Mellow" and r[1].total_chapters == 7 and r[1].format == "Manga", "search")
check(r[1].publishing_status == "Released" and r[1].start_year == 2008 and r[1].summary == "Bold text", "search fields")

creds.expires = M.NOW + 86400
http = M.http({ { body = { data = { mangas = { { id = "20862", chapters = 7, userRate = M.C.NULL } } } } } })
check(S.get(http, creds, 20862) == nil, "absent")
for api, key in pairs({ watching = "reading", completed = "completed", on_hold = "on_hold", dropped = "dropped",
    planned = "plan_to_read", rewatching = "rereading" }) do
    http = M.http({ { body = { data = { mangas = { { id = "1", chapters = 7, userRate = { id = "9", chapters = 3, status = api, score = 6 } } } } } } })
    local st = S.get(http, creds, 1)
    check(st.status == key and st.library_id == 9 and st.progress == 3 and st.score == 6 and st.total_chapters == 7, "status " .. api)
end
http = M.http({ { url = "/api/v2/user_rates/9", method = "PUT", check = function(_, body)
    check(body.user_rate.chapters == 4 and body.user_rate.status == "watching" and body.user_rate.score == nil, "update body")
end, body = { id = 9, chapters = 4, status = "watching", score = 6 } } })
local st = S.update(http, creds, 1, { progress = 4, status = "reading" }, { library_id = 9, status = "plan_to_read", progress = 3 })
check(st.status == "reading" and st.progress == 4 and st.score == 6, "updated")
http = M.http({ { body = { data = { mangas = { { id = "1", chapters = 7, userRate = M.C.NULL } } } } },
    { url = "/api/v2/user_rates", method = "POST", check = function(_, body)
        local u = body.user_rate
        check(u.user_id == 42 and u.target_id == 1 and u.target_type == "Manga" and u.status == "watching" and u.chapters == 1, "create body")
    end, body = { id = 10, chapters = 1, status = "watching", score = 0 } } })
st = S.update(http, { token = "SAT", user_id = "42", expires = M.NOW + 86400 }, 1, { progress = 1 })
check(st.library_id == 10 and st.status == "reading" and st.total_chapters == 7, "created")

-- ============================================================== Bangumi --
check(B.id == "bangumi" and B.login_kind == "token_paste" and not B.supports.remove and B.remove == nil, "bangumi interface")
http = M.http({ { url = "https://api.bgm.tv/v0/me", check = function(req) check(req.headers.Authorization == "Bearer BGMTOKEN1234567890", "me auth") end,
    body = { id = 3, username = "bgmuser", nickname = "Nick" } } })
creds = B.login(http, {}, { token = "Bearer BGMTOKEN1234567890" })
check(creds.token == "BGMTOKEN1234567890" and creds.username == "bgmuser", "login")
http = M.http({ { url = "https://api.bgm.tv/v0/search/subjects?limit=20", method = "POST", check = function(req, body)
    check(body.keyword == "四叶" and body.filter.type[1] == 1 and body.sort == "match", "search body")
    check(req.headers.Authorization == nil and req.user_agent, "public search with UA")
end, body = { data = {
    { id = 10086, name = "よつばと!", name_cn = "四叶妹妹！", platform = "漫画", date = "2003-08-27",
      images = { common = "c.jpg" }, eps = 0, summary = "Text" },
    { id = 2, name = "Novel", name_cn = "", platform = "小说" },
} } } })
r = B.search(http, nil, "四叶")
check(#r == 1 and r[1].remote_id == 10086 and r[1].title == "四叶妹妹！" and r[1].cover_url == "c.jpg", "search parse")
check(r[1].summary == "よつばと!\nText" and r[1].start_year == 2003 and r[1].total_chapters == nil, "search fields")
http = M.http({ { url = "/v0/users/bgmuser/collections/10086", code = 404 } })
check(B.get(http, creds, 10086) == nil, "not collected")
for typ, key in pairs({ [1] = "plan_to_read", [2] = "completed", [3] = "reading", [4] = "on_hold", [5] = "dropped" }) do
    http = M.http({ { body = { type = typ, ep_status = 5, rate = 7, subject = { eps = 20 } } } })
    st = B.get(http, creds, 10086)
    check(st.status == key and st.progress == 5 and st.score == 7 and st.total_chapters == 20, "type " .. typ)
end
http = M.http({ { url = "/v0/users/-/collections/10086", method = "PATCH", code = 204, check = function(_, body)
    check(body.ep_status == 6 and body.type == 3 and body.rate == nil, "patch body")
end } })
st = B.update(http, creds, 10086, { progress = 6, status = "reading" }, { status = "plan_to_read", progress = 5, score = 7 })
check(st.progress == 6 and st.status == "reading" and st.score == 7, "patched")
http = M.http({ { code = 404 }, { method = "POST", code = 202, check = function(_, body)
    check(body.type == 3 and body.ep_status == 1, "collect body")
end } })
st = B.update(http, creds, 10086, { progress = 1 })
check(st.status == "reading" and st.progress == 1, "collected")

print("Optional tracker tests passed: " .. M.count .. " checks")
