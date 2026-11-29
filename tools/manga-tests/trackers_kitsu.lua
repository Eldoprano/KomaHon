-- Deterministic Kitsu tracker tests (mocked HTTP). Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin = M.setup(repo)
local T = dofile(plugin .. "trackers/kitsu.lua")
local check, fails = M.check, M.fails

check(T.id == "kitsu" and T.login_kind == "password" and #T.statuses == 6, "interface")

-- login: password grant, password not stored, account + rating system
local http = M.http({
    { url = "https://kitsu.app/api/oauth/token", method = "POST", check = function(req, body)
        check(body.grant_type == "password" and body.username == "me@example.org" and body.password == "pw secret", "password grant")
        check(body.client_id and body.client_secret and req.headers.Authorization == nil, "public client")
    end, body = { access_token = "KAT", refresh_token = "KRT", created_at = 1000, expires_in = 2592000 } },
    { url = "https://kitsu.app/api/graphql", check = function(req, body)
        check(req.headers.Authorization == "Bearer KAT" and body.query:find("currentAccount"), "account query")
    end, body = { data = { currentAccount = { id = "55", ratingSystem = "REGULAR", profile = { id = "9", name = "kreader" } } } } },
})
local creds = T.login(http, {}, { username = "me@example.org", password = "pw secret" })
check(creds.token == "KAT" and creds.refresh_token == "KRT" and creds.expires == 1000 + 2592000, "tokens")
check(creds.username == "kreader" and creds.user_id == "55" and creds.rating_system == "regular", "account")
for _, v in pairs(creds) do check(v ~= "pw secret", "password not stored") end
http = M.http({ { code = 401 } })
local err = fails(function() T.login(http, {}, { username = "a", password = "hunter2" }) end, "wrong e%-mail or password", "bad login")
M.no_secret(err, "hunter2", "login error")
fails(function() T.login(M.http({}), {}, "token") end, "e%-mail and password", "password login needs table")

-- rating systems: display <-> ratingTwenty
local adv, reg, simple = T.scoreFormat({ rating_system = "advanced" }), T.scoreFormat({ rating_system = "regular" }),
    T.scoreFormat({ rating_system = "simple" })
check(T.toRaw(adv, 7.5) == 15 and T.fromRaw(adv, 15) == 7.5 and T.toRaw(adv, 0) == nil, "advanced")
check(T.toRaw(reg, 3.5) == 14 and T.fromRaw(reg, 14) == 3.5 and T.fromRaw(reg, 15) == 3.5, "regular stars round down")
check(T.toRaw(simple, 3) == 14 and T.fromRaw(simple, 13) == 2 and T.fromRaw(simple, 20) == 4, "simple smileys")
check(T.fromRaw(adv, M.C.NULL) == 0 and T.fromRaw(adv, 1) == 0, "unrated")
check(#simple.options == 5 and #reg.options == 11 and #adv.options == 20, "option counts")
check(T.scoreFormat(nil) == adv and T.score_format(creds) == reg, "default advanced; score_format(creds)")
check(reg.step == 0.5 and simple.step == 1 and adv.step == nil and reg.max == 5 and adv.max == 10, "choice steps for simple UIs")

-- search: public, novels filtered, fields
http = M.http({ { check = function(req, body)
    check(req.headers.Authorization == nil and body.variables.q == "Yotsuba", "public search")
    check(body.query:find("searchMangaByTitle%(title: %$q, first: 20%)"), "search query")
end, body = { data = { searchMangaByTitle = { nodes = {
    { id = "272", slug = "yotsubato", titles = { preferred = "Yotsubato!" }, chapterCount = M.C.NULL,
      posterImage = { views = { { url = "small.jpg" } }, original = { url = "orig.jpg" } },
      description = { en = "Daily life" }, status = "CURRENT", subtype = "MANGA", startDate = "2003-03-21" },
    { id = "1", slug = "n", titles = { preferred = "Novel" }, subtype = "NOVEL" },
    { id = "2", titles = { canonical = "Canon" }, chapterCount = 6, posterImage = { views = {}, original = { url = "o.jpg" } },
      status = "FINISHED", subtype = "OEL" },
} } } } } })
local r = T.search(http, nil, "Yotsuba")
check(#r == 2 and r[1].remote_id == 272 and r[1].title == "Yotsubato!" and r[1].cover_url == "small.jpg", "result 1")
check(r[1].url == "https://kitsu.app/manga/yotsubato" and r[1].publishing_status == "Current" and r[1].start_year == 2003, "result fields")
check(r[1].summary == "Daily life" and r[1].format == "Manga" and r[1].total_chapters == nil, "summary/format")
check(r[2].title == "Canon" and r[2].cover_url == "o.jpg" and r[2].format == "OEL" and r[2].total_chapters == 6, "result 2")
http = M.http({ { check = function(_, body) check(body.variables.slug == "yotsubato" and body.query:find("findMangaBySlug"), "slug lookup") end,
    body = { data = { findMangaBySlug = { id = "272", titles = { preferred = "Y" } } } } } })
check(T.search(http, nil, "id:yotsubato")[1].remote_id == 272, "id: slug")

-- get: status mapping, reconsuming, dates
creds = { token = "KAT", refresh_token = "KRT", expires = M.NOW + 86400 * 20, rating_system = "advanced" }
http = M.http({ { body = { data = { findMangaById = { id = "272", chapterCount = 30, myLibraryEntry = M.C.NULL } } } } })
local state, info = T.get(http, creds, 272)
check(state == nil and info.total_chapters == 30, "absent")
for api, key in pairs({ CURRENT = "reading", COMPLETED = "completed", ON_HOLD = "on_hold", DROPPED = "dropped", PLANNED = "plan_to_read" }) do
    http = M.http({ { check = function(req, body)
        check(req.headers.Authorization == "Bearer KAT" and body.variables.id == "272", "get auth + id")
    end, body = { data = { findMangaById = { id = "272", chapterCount = 30, myLibraryEntry = {
        id = "777", progress = 4, rating = 16, status = api, reconsuming = false,
        startedAt = "2024-05-06T00:00:00.000Z", finishedAt = M.C.NULL } } } } } })
    state = T.get(http, creds, 272)
    check(state.status == key and state.library_id == "777" and state.progress == 4 and state.score == 8, "status " .. api)
    check(state.start_date == "2024-05-06" and state.finish_date == nil and state.total_chapters == 30, "dates")
end
http = M.http({ { body = { data = { findMangaById = { id = "1", myLibraryEntry = { id = "1", progress = 1,
    status = "CURRENT", reconsuming = true } } } } } })
check(T.get(http, creds, 1).status == "rereading", "reconsuming -> rereading")

-- update existing: dynamic mutation with only given fields
http = M.http({ { check = function(req, body)
    check(body.query:find("libraryEntry { update%(input: {") and body.variables.id == "777", "update by entry id")
    check(body.variables.progress == 5 and body.variables.rating == 18 and body.variables.status == "COMPLETED", "update vars")
    check(body.variables.reconsuming == false and body.variables.finishedAt == "2026-03-15T00:00:00Z", "reconsuming + date")
    check(body.query:find("%$startedAt: ISO8601DateTime") and req.body:find('"startedAt":null'), "date cleared")
end, body = { data = { libraryEntry = { update = { errors = {}, libraryEntry = { id = "777", progress = 5, rating = 18,
    status = "COMPLETED", reconsuming = false, finishedAt = "2026-03-15T00:00:00Z" } } } } } } })
state = T.update(http, creds, 272, { progress = 5, score = 9, status = "completed", finish_date = "2026-03-15", start_date = false },
    { library_id = "777", status = "reading", progress = 4, total_chapters = 5 })
check(state.status == "completed" and state.score == 9 and state.finish_date == "2026-03-15" and state.total_chapters == 5, "updated")
http = M.http({ { check = function(_, body)
    check(body.variables.status == nil and body.variables.rating == nil and not body.query:find("%$rating"), "progress only")
end, body = { data = { libraryEntry = { update = { libraryEntry = { id = "777", progress = 6, status = "CURRENT" } } } } } } })
T.update(http, creds, 272, { progress = 6 }, { library_id = "777", status = "reading" })
http = M.http({ { check = function(req) check(req.body:find('"rating":null'), "score 0 clears rating") end,
    body = { data = { libraryEntry = { update = { libraryEntry = { id = "777", progress = 6, status = "CURRENT" } } } } } } })
check(T.update(http, creds, 272, { score = 0 }, { library_id = "777" }).score == 0, "cleared score")

-- create when missing (with start date)
http = M.http({
    { body = { data = { findMangaById = { id = "272", chapterCount = 30, myLibraryEntry = M.C.NULL } } } },
    { check = function(_, body)
        check(body.query:find("create%(input: {") and body.query:find("mediaType: MANGA"), "create mutation")
        check(body.variables.mediaId == "272" and body.variables.status == "CURRENT" and body.variables.progress == 1, "create vars")
        check(body.variables.startedAt == "2026-03-15T00:00:00Z", "start date on create")
    end, body = { data = { libraryEntry = { create = { libraryEntry = { id = "778", progress = 1, status = "CURRENT",
        startedAt = "2026-03-15T00:00:00Z" } } } } } },
})
state = T.update(http, creds, 272, { progress = 1, start_date = "2026-03-15" })
check(state.library_id == "778" and state.status == "reading" and state.total_chapters == 30, "created")
-- mutation-level errors
http = M.http({ { body = { data = { libraryEntry = { update = { errors = { { message = "nope" } }, libraryEntry = M.C.NULL } } } } } })
fails(function() T.update(http, creds, 272, { progress = 2 }, { library_id = "777" }) end, "rejected by Kitsu", "payload errors")
http = M.http({ { body = { errors = { { message = "Not authenticated" } } } } })
fails(function() T.get(http, creds, 272) end, "log in again", "graphql auth error")
http = M.http({ { body = { errors = { { message = "You must be authorized to view your library entry" } },
    data = { findMangaById = { myLibraryEntry = M.C.NULL } } } } })
fails(function() T.get(http, creds, 272) end, "log in again", "live Kitsu auth message")

-- refresh via refresh_token when near expiry
local near = { token = "OLD", refresh_token = "KRT", expires = M.NOW + 10 }
http = M.http({
    { url = "/api/oauth/token", check = function(_, body) check(body.grant_type == "refresh_token" and body.refresh_token == "KRT", "refresh form") end,
      body = { access_token = "NEW", refresh_token = "KRT2", created_at = M.NOW, expires_in = 100 } },
    { check = function(req) check(req.headers.Authorization == "Bearer NEW", "new token") end,
      body = { data = { findMangaById = { id = "1", myLibraryEntry = M.C.NULL } } } },
})
T.get(http, near, 1)
check(near.token == "NEW" and near.refresh_token == "KRT2" and near.expires == M.NOW + 100, "refreshed")

-- remove
http = M.http({
    { body = { data = { findMangaById = { id = "272", myLibraryEntry = { id = "777", progress = 1, status = "CURRENT" } } } } },
    { check = function(_, body) check(body.query:find("delete(input: { id: $id })", 1, true) and body.variables.id == "777", "delete") end,
      body = { data = { libraryEntry = { delete = { libraryEntry = { id = "777" } } } } } },
})
check(T.remove(http, creds, 272), "removed")

print("Kitsu tracker tests passed: " .. M.count .. " checks")
