-- Registry, shared helpers and the Mihon-style auto-update rule (mocked).
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin, C = M.setup(repo)
local Trackers = dofile(plugin .. "trackers/init.lua")
local check, fails = M.check, M.fails

-- ------------------------------------------------ interface conformance --
local ids = {}
local KINDS = { token_paste = true, oauth_pkce_code_paste = true, oauth_code_paste = true, password = true }
local KEYS = { reading = true, completed = true, on_hold = true, dropped = true, plan_to_read = true, rereading = true }
for _, T in ipairs(Trackers.list()) do
    ids[#ids + 1] = T.id
    check(Trackers.get(T.id) == T, T.id .. " get")
    check(type(T.name) == "string" and KINDS[T.login_kind] and type(T.login_help) == "string", T.id .. " fields")
    check(type(T.statuses) == "table" and #T.statuses >= 5, T.id .. " statuses")
    for _, s in ipairs(T.statuses) do check(KEYS[s.key] and type(s.label) == "string", T.id .. " status " .. tostring(s.key)) end
    -- A table, or (AniList/Kitsu: depends on the user's setting) function(creds) -> table.
    check(type(T.score_format) == "table" or type(T.score_format) == "function", T.id .. " score format field")
    local fmt = Trackers.scoreFormat(T.id, nil)
    check(type(fmt) == "table" and type(fmt.max) == "number" and fmt.min == 0, T.id .. " score format")
    if type(T.score_format) == "function" then check(T.score_format(nil) == fmt, T.id .. " score_format(creds)") end
    if T.needs_client_id ~= nil then check(T.login_kind ~= "password", T.id .. " client id only for token/oauth") end
    for _, fn in ipairs({ "isLoggedIn", "login", "search", "get", "update", "url", "scoreFormat" }) do
        check(type(T[fn]) == "function", T.id .. "." .. fn)
    end
    check(T.supports.remove == (T.remove ~= nil), T.id .. " remove support flag")
    check((T.login_kind:find("^oauth") == nil) or type(T.loginUrl) == "function", T.id .. " loginUrl for oauth")
    check(T.isLoggedIn(nil) == false and T.isLoggedIn({}) == false and T.isLoggedIn({ token = "x" }) == true, T.id .. " isLoggedIn")
    for _, o in ipairs(Trackers.scoreOptions(fmt)) do
        check(type(o.value) == "number" and type(o.label) == "string", T.id .. " score option")
    end
end
check(table.concat(ids, ",") == "anilist,mal,kitsu,mangaupdates,shikimori,bangumi", "registry order")
check(Trackers.get("anilist").needs_client_id and Trackers.get("mal").needs_client_id
    and Trackers.get("shikimori").needs_client_secret and not Trackers.get("bangumi").needs_client_id, "client id flags")
local cid, csec = C.client_credentials({ client_id = " abc:def " })
check(cid == "abc" and csec == "def", "id:secret split")
cid, csec = C.client_credentials({ client_id = "abc", client_secret = "s" })
check(cid == "abc" and csec == "s", "separate secret")
check(C.input_text({ token = "t", code = "t" }, "code", "token") == "t" and C.input_text("x", "code") == "x", "input_text")
check(Trackers.get("nope") == nil, "unknown id")
check(Trackers.statusLabel("mangaupdates", "plan_to_read") == "Wish list", "service-specific labels")

-- score helpers
local opts = Trackers.scoreOptions(C.points(10, 0.5))
check(#opts == 21 and opts[1].label == "-" and opts[2].label == "0.5" and opts[21].value == 10, "half-point options")
check(Trackers.scoreLabel(C.points(5, 1, " ★"), 3) == "3 ★" and Trackers.scoreLabel(C.points(10, 1), 0) == "-", "labels")
check(C.check_score("X", C.points(10, 0.1), 7.34) == 7.3, "snap to step")
fails(function() C.check_score("X", C.points(10, 1), 11) end, "between 0 and 10", "range")

-- safe errors
check(C.safe_error("HTTP 404 from api.example.org; source may require browser verification") == "HTTP 404 from api.example.org", "http error kept")
check(C.safe_error("boom Authorization: Bearer SECRET") == "network request failed", "unknown error hidden")
check(C.jwt_exp("x.eyJleHAiOjE4MDAwMDAwMDB9.y") == 1800000000 and C.jwt_exp("nope") == nil, "jwt exp")
check(C.url_param("http://localhost/?code=a%2Bb&state=s", "code") == "a+b", "url param decode")

-- --------------------------------------------- fake tracker for the rule --
local Fake = { id = "fake", name = "Fake", login_kind = "token_paste", login_help = "", statuses = C.statuses(
    { "reading", "completed", "on_hold", "dropped", "plan_to_read", "rereading" }), score_format = C.points(10, 1),
    supports = { dates = true, remove = false } }
local remote, updates, gets = {}, {}, 0
function Fake.isLoggedIn(c) return type(c) == "table" and c.token ~= nil end
function Fake.get(_, _, id)
    gets = gets + 1
    if remote.fail then error("Fake: HTTP 500 from fake.test", 0) end
    if remote[id] == nil then return nil, { total_chapters = remote.total } end
    local s = {}
    for k, v in pairs(remote[id]) do s[k] = v end
    return s
end
function Fake.update(_, _, id, changes, current)
    updates[#updates + 1] = { id = id, changes = changes, current = current }
    local s = {}
    for k, v in pairs(current or { progress = 0 }) do s[k] = v end
    for k, v in pairs(changes) do s[k] = v end
    remote[id] = s
    return s
end
Trackers.register(Fake)
check(Trackers.get("fake") == Fake and Trackers.ORDER[#Trackers.ORDER] == "fake", "register")

local settings = { fake = { token = "t" } }
local function run(link, chapter, state, total)
    remote, updates, gets = { total = total }, {}, 0
    if state then remote[1] = state end
    local entry = { trackers = { fake = link } }
    local res = Trackers.onChapterRead(nil, settings, entry, chapter)
    return res.fake, updates[1], entry.trackers.fake
end

local res, up, link
-- 1. local link already beyond -> no network at all
res, up = run({ remote_id = 1, progress = 10 }, 10, { status = "reading", progress = 10 })
check(not res.updated and res.skipped:find("already") and gets == 0 and up == nil, "local skip without requests")
-- 2. remote ahead -> never decreases, link refreshed
res, up, link = run({ remote_id = 1, progress = 5 }, 10, { status = "reading", progress = 12 })
check(not res.updated and up == nil and link.progress == 12, "remote ahead: no decrease, link synced")
-- 3. equal remote -> no duplicate update
res, up = run({ remote_id = 1 }, 7, { status = "reading", progress = 7 })
check(not res.updated and up == nil, "equal progress not resent")
-- 4. plan_to_read -> reading, start date on first progress
res, up, link = run({ remote_id = 1 }, 1, { status = "plan_to_read", progress = 0 }, nil)
check(res.updated and up.changes.progress == 1 and up.changes.status == "reading", "plan -> reading")
check(up.changes.start_date == M.TODAY and link.start_date == M.TODAY and link.status == "reading", "start date set")
-- 5. existing start date and later progress -> no date, status kept
res, up = run({ remote_id = 1 }, 6, { status = "reading", progress = 5, start_date = "2025-01-01" })
check(up.changes.status == nil and up.changes.start_date == nil and up.changes.progress == 6, "plain increment")
-- 6. progress without start date but not first -> no start date (unknown)
res, up = run({ remote_id = 1 }, 6, { status = "reading", progress = 5 })
check(up.changes.start_date == nil, "no invented start date")
-- 7. on_hold / dropped -> reading (Mihon), rereading stays
for _, st in ipairs({ "on_hold", "dropped" }) do
    res, up = run({ remote_id = 1 }, 3, { status = st, progress = 2, start_date = "2025-01-01" })
    check(up.changes.status == "reading", st .. " -> reading")
end
res, up = run({ remote_id = 1 }, 3, { status = "rereading", progress = 2, start_date = "2025-01-01" }, 10)
check(up.changes.status == nil, "rereading kept")
-- 8. reaching total -> completed + finish date (also when rereading)
res, up, link = run({ remote_id = 1 }, 12, { status = "reading", progress = 11, start_date = "2025-01-01", total_chapters = 12 })
check(up.changes.status == "completed" and up.changes.finish_date == M.TODAY and link.status == "completed", "completed at total")
res, up = run({ remote_id = 1 }, 12, { status = "rereading", progress = 11, start_date = "2025-01-01", finish_date = "2024-01-01", total_chapters = 12 })
check(up.changes.status == "completed" and up.changes.finish_date == nil, "reread completes, keeps first finish date")
res, up = run({ remote_id = 1, total_chapters = 12 }, 13, { status = "reading", progress = 11, start_date = "2025-01-01" })
check(up.changes.status == "completed", "beyond total (link total) -> completed")
-- 9. completed stays completed when total unknown and progress grows
res, up = run({ remote_id = 1 }, 20, { status = "completed", progress = 19, start_date = "2025-01-01" })
check(up.changes.status == nil and up.changes.progress == 20, "completed kept")
-- 10. not on list -> added as reading (current=false), start date
res, up, link = run({ remote_id = 1 }, 2, nil, 50)
check(res.updated and up.current == false and up.changes.status == "reading" and up.changes.start_date == M.TODAY, "add missing")
check(link.total_chapters == 50 and link.progress == 2, "total from media info")
-- 11. fractional / invalid chapter numbers
res, up = run({ remote_id = 1 }, 10.5, { status = "reading", progress = 9, start_date = "x" })
check(up.changes.progress == 10, "10.5 counts as 10")
res = run({ remote_id = 1 }, 0.5, { status = "reading", progress = 0 })
check(not res.updated and res.skipped and gets == 0, "chapter < 1 ignored")
res = run({ remote_id = 1 }, nil, nil)
check(res.skipped == "no chapter number", "nil chapter")
-- 12. errors are captured, never thrown; other trackers still run
remote = { fail = true }
local entry = { trackers = { fake = { remote_id = 1 }, anilist = { remote_id = 5 } } }
local all = Trackers.onChapterRead(nil, settings, entry, 3)
check(all.fake.error:find("HTTP 500") and not all.fake.updated, "error captured")
check(all.anilist.skipped == "not logged in", "not logged in skipped")
all = Trackers.onChapterRead(nil, settings, { trackers = { fake = { title = "unlinked" } } }, 3)
check(all.fake.skipped == "not linked", "unlinked skipped")
all = Trackers.onChapterRead(nil, nil, nil, 3)
check(next(all) == nil, "nil entry tolerated")
all = Trackers.onChapterRead(nil, settings, { trackers = { fake = { remote_id = 1 }, other = { remote_id = 1 } } }, 3,
    { trackers = { "other" } })
check(all.fake == nil and all.other.skipped == "unknown tracker", "opts.trackers filter")

-- ------------------------------------- end-to-end through AniList (mock) --
local AL = Trackers.get("anilist")
local alcreds = { anilist = { token = "aaaaaaaaaaaaaaaaaaaa.bbbb.cccc", score_format = "POINT_10" } }
local http = M.http({
    { body = { data = { Media = { id = 5, chapters = 3, mediaListEntry = { id = 77, status = "PLANNING", progress = 2,
        score = 80, startedAt = { year = 2025, month = 1, day = 1 } } } } } },
    { check = function(_, body)
        check(body.variables.id == 77 and body.variables.progress == 3 and body.variables.status == "COMPLETED", "anilist completes")
        check(body.variables.completedAt.year == 2026 and body.variables.startedAt == nil and body.variables.scoreRaw == nil, "dates/score")
    end, body = { data = { SaveMediaListEntry = { id = 77, status = "COMPLETED", progress = 3, score = 80,
        startedAt = { year = 2025, month = 1, day = 1 }, completedAt = { year = 2026, month = 3, day = 15 }, media = { chapters = 3 } } } } },
})
entry = { trackers = { anilist = { remote_id = 5, progress = 2 } } }
all = Trackers.onChapterRead(http, alcreds, entry, 3)
check(all.anilist.updated and entry.trackers.anilist.status == "completed" and entry.trackers.anilist.score == 8, "anilist e2e")
check(entry.trackers.anilist.finish_date == "2026-03-15" and entry.trackers.anilist.library_id == 77, "link updated")
check(AL.STATUS_FROM_API.PLANNING == "plan_to_read", "anilist mapping exported")

-- MangaUpdates has no dates: none are sent
http = M.http({
    { url = "/lists/series/9", code = 404 },
    { url = "/v1/lists/series", check = function(_, body) check(body[1].list_id == 0 and body[1].status.chapter == 1, "mu add reading") end,
      body = { status = "success" } },
})
entry = { trackers = { mangaupdates = { remote_id = 9 } } }
all = Trackers.onChapterRead(http, { mangaupdates = { token = "S" } }, entry, 1)
check(all.mangaupdates.updated and entry.trackers.mangaupdates.start_date == nil, "mu without dates")

-- -------------------------------------------------------------- bind --
remote, updates = {}, {}
entry = {}
link = Trackers.bind(nil, settings, entry, "fake", { remote_id = 1, title = "T", url = "u", total_chapters = 9 }, 4)
check(entry.trackers.fake == link and link.title == "T" and link.progress == 4 and link.status == "reading", "bind adds reading")
check(updates[1].current == false and updates[1].changes.start_date == M.TODAY, "bind add uses known-absent")
remote = { [1] = { status = "on_hold", progress = 10 } }
updates = {}
link = Trackers.bind(nil, settings, entry, "fake", { remote_id = 1, title = "T" }, 4)
check(#updates == 0 and link.progress == 10 and link.status == "on_hold", "bind keeps remote ahead")
remote, updates = {}, {}
link = Trackers.bind(nil, settings, {}, "fake", { remote_id = 1, title = "T" }, 0)
check(link.status == "plan_to_read" and updates[1].changes.progress == nil, "bind unread -> plan to read")
fails(function() Trackers.bind(nil, {}, {}, "fake", { remote_id = 1 }, 0) end, "not logged in", "bind needs login")

-- ------------------------------------------------- logout / migration --
local kept = Trackers.logout(nil, "mal", { client_id = "CID", token = "AT", refresh_token = "RT", username = "u" })
check(kept.client_id == "CID" and kept.token == nil and kept.refresh_token == nil, "logout keeps client id only")
local st = {}
local library = { ["src:1"] = { anilist = { id = 42, title = "Old" } }, ["src:2"] = { trackers = { anilist = { remote_id = 9 } }, anilist = { id = 1 } } }
check(Trackers.migrateLegacy(st, "aaaaaaaaaaaaaaaaaaaa.eyJleHAiOjE4MDAwMDAwMDB9.c", library), "migrated")
check(st.anilist.token and st.anilist.expires == 1800000000, "legacy token")
check(library["src:1"].trackers.anilist.remote_id == 42 and library["src:2"].trackers.anilist.remote_id == 9, "legacy links, existing kept")
check(not Trackers.migrateLegacy(st, "other", library), "idempotent")

-- -------------------------------------------------------- USB files --
local dir = os.tmpname()
os.remove(dir)
assert(os.execute("mkdir -p '" .. dir .. "'"))
local p = Trackers.writeLoginFile(dir, "mal", "https://myanimelist.net/v1/oauth2/authorize?x=1")
local f = io.open(p, "rb"); local text = f:read("*a"); f:close()
check(text:find("^https://myanimelist.net/v1/oauth2/authorize%?x=1\n"), "login file starts with URL")
fails(function() Trackers.readCodeFile(dir, "mal") end, "not found", "missing code file")
check(Trackers.codeFilePath(dir, "mal"):find("mangalibrary%-mal%-token%.txt$"), "UI/ANILIST.md file name")
f = io.open(Trackers.codeFilePath(dir, "mal"), "wb"); f:write("\239\187\191\r\n  http://localhost/?code=abc&state=z  \r\nignored\n"); f:close()
check(Trackers.readCodeFile(dir, "mal") == "http://localhost/?code=abc&state=z", "BOM/CRLF trimmed, first line")
check(io.open(Trackers.codeFilePath(dir, "mal"), "rb") == nil, "code file removed after import")
f = io.open(Trackers.codeFilePath(dir, "mal"), "wb"); f:write("\n \n"); f:close()
fails(function() Trackers.readCodeFile(dir, "mal") end, "empty", "empty file")
os.remove(Trackers.codeFilePath(dir, "mal")); os.remove(p); os.remove(dir)

print("Tracker registry tests passed: " .. M.count .. " checks")
