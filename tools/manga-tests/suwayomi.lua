-- Deterministic Suwayomi bridge tests. No network: GraphQL responses are
-- fixtures captured from a live Suwayomi-Server v2.4.2373 (Keiyoushi
-- MangaPill + MangaDex extensions), see tools/manga-tests/suwayomi_live.lua.
local repo = assert(os.getenv("MANGA_REPO") or arg[1], "Set MANGA_REPO to the checkout path")
local Suwayomi = dofile(repo .. "/plugins/mangalibrary.koplugin/suwayomi.lua")
local json = require("dkjson")
local FIX = repo .. "/tools/manga-tests/fixtures/suwayomi/"

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. message, 2) end
    count = count + 1
end
local function fixture(name)
    local f = assert(io.open(FIX .. name .. ".json", "rb"), "missing fixture " .. name)
    local data = assert(json.decode(f:read("*a")))
    f:close()
    return data.response
end
local function copy(t) return json.decode(json.encode(t)) end

-- Stub http.lua: routes on a substring of the GraphQL document.
local function stub(routes)
    local http = { calls = {} }
    function http:request(opts)
        local multipart = tostring(opts.headers and opts.headers["Content-Type"] or ""):find("multipart", 1, true)
        local req = (not multipart and json.decode(opts.body or "{}")) or {}
        local call = { url = opts.url, method = opts.method, headers = opts.headers, opts = opts,
            query = req.query or "", variables = req.variables or {} }
        if multipart then
            local ops = json.decode(opts.body:match('name="operations"\r\n\r\n([^\r]*)') or "{}") or {}
            call.query, call.multipart = "MULTIPART " .. tostring(ops.query), opts.body
        end
        self.calls[#self.calls + 1] = call
        for _, r in ipairs(routes) do
            if call.query:find(r[1], 1, true) then
                local res = r[2]
                if type(res) == "function" then res = res(call) end
                if type(res) == "string" then res = fixture(res) end
                if res.__http then return res.__http end
                return { code = 200, headers = {}, body = json.encode(res) }
            end
        end
        error("Unexpected GraphQL request: " .. call.query)
    end
    return http
end
local MODERN = { "__type(name:\"Mutation\")", "mutation_fields" }
-- Cached-id checks and page addresses have their own test (direct_images.lua).
local CFG = { url = "http://kobo-server.lan:4567/", username = "reader", password = "pa:ss wörd",
    verify_ids = false, direct_images = false }

-- Configuration and helpers ------------------------------------------------
check(Suwayomi._base64("") == "" and Suwayomi._base64("f") == "Zg==" and Suwayomi._base64("fo") == "Zm8="
    and Suwayomi._base64("foo") == "Zm9v" and Suwayomi._base64("foobar") == "Zm9vYmFy", "RFC 4648 base64 vectors")
local c = Suwayomi.new(stub({}), CFG)
check(c.base == "http://kobo-server.lan:4567" and c.allow_http, "trailing slash stripped, http allowed")
check(c:authHeaders().Authorization == "Basic " .. Suwayomi._base64("reader:pa:ss wörd"), "Basic auth header")
check(c:absolute("/api/v1/manga/1/thumbnail") == "http://kobo-server.lan:4567/api/v1/manga/1/thumbnail", "absolute path")
check(c:absolute("https://cdn.test/x.jpg") == "https://cdn.test/x.jpg" and c:absolute(nil) == nil, "absolute keeps full URLs")
local sub = Suwayomi.new(stub({}), { url = "https://example.test/suwayomi/api/graphql" })
check(sub.base == "https://example.test/suwayomi" and not sub.allow_http, "subpath and /api/graphql suffix")
check(sub:absolute("/api/v1/x") == "https://example.test/suwayomi/api/v1/x", "reverse-proxy prefix added")
check(sub:absolute("/suwayomi/api/v1/x") == "https://example.test/suwayomi/api/v1/x", "server subpath not doubled")
check(next(sub:authHeaders()) == nil, "no auth headers without username")
check(Suwayomi.new(stub({}), { url = "192.168.1.5:4567" }).base == "http://192.168.1.5:4567", "scheme defaults to http")
check(not pcall(Suwayomi.new, stub({}), { url = "http://user:pw@host:4567" }), "credentials in URL rejected")
check(not pcall(Suwayomi.new, stub({}), { url = "" }), "empty URL rejected")
check(not pcall(Suwayomi.new, stub({}), { url = "http://h/?q=1" }), "query in URL rejected")
check(Suwayomi._seconds("1793349971000") == 1793349971 and Suwayomi._seconds("1795921844") == 1795921844
    and Suwayomi._seconds("0") == nil and Suwayomi._seconds(nil) == nil, "timestamps ms/s -> seconds")

-- Transport and errors -------------------------------------------------------
local http = stub({ MODERN, { "aboutServer", "about" } })
c = Suwayomi.new(http, CFG)
local about = c:about()
check(about.name == "Suwayomi-Server" and about.version == "v2.4.2373" and about.build_type == "Stable", "about")
local call = http.calls[1]
check(call.url == "http://kobo-server.lan:4567/api/graphql" and call.method == "POST", "GraphQL endpoint")
check(call.opts.allow_http == true and call.opts.full == true, "allow_http + full response")
check(call.headers["Content-Type"] == "application/json" and call.headers.Authorization:find("^Basic "), "request headers")
check(call.opts.body:find('"variables":{}', 1, true), "empty variables encode as an object")

local function raw(code, body, headers) return { __http = { code = code, body = body or "", headers = headers or {} } } end
local ok, err = pcall(c.about, Suwayomi.new(stub({ { "aboutServer", raw(404, "Not Found", { ["www-authenticate"] = "Basic" }) } }), CFG))
check(not ok and err:find("rejected the login", 1, true), "404 + WWW-Authenticate means bad credentials")
ok, err = pcall(c.about, Suwayomi.new(stub({ { "aboutServer", raw(401) } }), CFG))
check(not ok and err:find("HTTP 401", 1, true), "401 is a login error")
ok, err = pcall(c.about, Suwayomi.new(stub({ { "aboutServer", raw(404, "Not Found") } }), CFG))
check(not ok and err:find("No Suwayomi GraphQL API", 1, true), "plain 404 means wrong URL")
ok, err = pcall(c.about, Suwayomi.new(stub({ { "aboutServer", raw(200, "<html>proxy login</html>") } }), CFG))
check(not ok and err:find("invalid response", 1, true), "non-JSON response")
ok, err = pcall(c.about, Suwayomi.new(stub({ { "aboutServer", { errors = { { message =
    "Exception while fetching data (/sources) : Unauthorized\r\n\r\nsuwayomi.Foo: trace\n\tat x" } } } } }), CFG))
check(not ok and err == "Suwayomi: /sources: Unauthorized", "GraphQL error trimmed to first line")

-- UI_LOGIN (JWT): login, bearer, re-login on expiry
local logins = 0
local expired = true
http = stub({
    { "login(input", function(call)
        logins = logins + 1
        check(call.variables.u == "reader" and call.variables.p == "pa:ss wörd", "login variables")
        return { data = { login = { accessToken = "tok" .. logins, refreshToken = "ref" } } }
    end },
    { "refreshToken(", function() return { data = { refreshToken = { accessToken = "renewed" } } } end },
    { "aboutServer", function(call)
        if call.headers.Authorization == "Bearer tok1" and expired then
            expired = false
            return { errors = { { message = "Exception while fetching data (/x) : Unauthorized" } } }
        end
        return "about"
    end },
})
c = Suwayomi.new(http, { url = "http://h:4567", username = "reader", password = "pa:ss wörd", auth_mode = "ui_login" })
check(c:about().version == "v2.4.2373" and logins == 2, "expired token triggers one fresh login")
check(c:authHeaders().Authorization == "Bearer tok2", "bearer header for images")
c.token_time = os.time() - Suwayomi.TOKEN_RENEW_AFTER - 5
c:about()
check(c.access_token == "renewed" and logins == 2, "old token renewed with refreshToken before use")
ok, err = pcall(Suwayomi.about, Suwayomi.new(stub({ { "login(input", { errors = { { message =
    "Exception while fetching data (/login) : Incorrect username or password." } } } } }),
    { url = "http://h:4567", username = "x", password = "y", auth_mode = "ui_login" }))
check(not ok and err:find("rejected the login", 1, true) and err:find("Incorrect", 1, true), "JWT login failure")

-- Sources ------------------------------------------------------------------
http = stub({ MODERN, { "sources{nodes", "sources" } })
c = Suwayomi.new(http, CFG)
local sources = c:sources()
check(#sources == 4, "local source hidden by default")
check(sources[1].lang <= sources[#sources].lang, "sorted by language")
local dex, pill
for _, s in ipairs(sources) do
    if s.id == "2499283573021220255" then dex = s end
    if s.id == "8448310129093543312" then pill = s end
end
check(dex and dex.display_name == "MangaDex (EN)" and dex.lang == "en" and dex.supports_latest, "MangaDex EN source")
check(type(dex.id) == "string" and dex.pkg == "eu.kanade.tachiyomi.extension.all.mangadex", "64-bit id kept as string")
check(dex.nsfw == false and dex.content_warning == "mixed", "content warning")
check(dex.icon_url == "http://kobo-server.lan:4567/api/v1/extension/icon/eu.kanade.tachiyomi.extension.all.mangadex"
    and dex.icon_headers.Authorization, "icon on server with auth")
check(#c:sources({ include_local = true }) == 5, "include_local")

-- Source adapter ---------------------------------------------------------------
http = stub({ MODERN,
    { "source(id:$id){filters", "filters_mangadex" },
    { "fetchSourceManga", function(call)
        local v = call.variables
        if v.s == pill.id and v.t == "POPULAR" then return "popular_mangapill" end
        if v.s == pill.id and v.t == "SEARCH" then return "search_mangapill" end
        if v.s == dex.id then return "popular_mangadex" end
        error("unexpected fetchSourceManga")
    end },
    { "fetchMangaAndChapters(input:{id:$id,fetchManga:true", function(call)
        return call.variables.id == 1 and "details_mangapill" or "details_mangadex" end },
    { "fetchMangaAndChapters(input:{id:$id,fetchManga:false", function(call)
        return call.variables.id == 1 and "chapters_mangapill" or "chapters_mangadex" end },
    { "fetchChapterPages(input:{chapterId:$id,format", "pages_jpeg" },
    { "fetchChapterPages", "pages" },
})
c = Suwayomi.new(http, CFG)
local A = c:makeSource(pill)
check(A.id == "suwayomi:8448310129093543312" and A.name == "MangaPill (EN)" and A.lang == "en"
    and A.version == 1 and A.supports_latest == true and A.filters == nil, "adapter fields")
for _, m in ipairs({ "popular", "latest", "search", "details", "chapters", "pages" }) do
    check(type(A[m]) == "function", "adapter has " .. m)
end
local pop = A:popular(http, 1)
check(#pop.items == 10 and pop.has_next == false, "popular page")
local berserk = pop.items[1]
check(berserk.id == "/manga/1/berserk" and berserk.suwayomi_id == "1" and berserk.title == "Berserk"
    and berserk.url == "https://mangapill.com/manga/1/berserk", "item id = source URL, numeric id kept, web url")
check(berserk.cover_url == "http://kobo-server.lan:4567/api/v1/manga/1/thumbnail"
    and berserk.cover_headers.Authorization, "cover through server with auth")
local last = http.calls[#http.calls]
check(last.variables.t == "POPULAR" and last.variables.p == 1 and last.variables.s == pill.id, "popular variables")
A:search(http, "", 2)
check(http.calls[#http.calls].variables.t == "POPULAR" and http.calls[#http.calls].variables.p == 2, "empty search = popular")
local found = A:search(http, "solo", 1)
check(#found.items == 8 and http.calls[#http.calls].variables.q == "solo", "search query")
local d = A:details(http, berserk)
check(d.id == "/manga/1/berserk" and d.suwayomi_id == "1" and d.title == "Berserk" and d.status == "ongoing" and #d.genres == 10
    and d.author == nil and #d.description > 100, "details mapping (empty author -> nil)")
local chapters = A:chapters(http, berserk)
check(#chapters == 6 and chapters[1].id == "/chapters/1-20386000/berserk-chapter-386" and chapters[1].suwayomi_id == "405"
    and chapters[6].suwayomi_id == "1", "chapters newest first by sourceOrder, ids = source URLs")
check(chapters[1].number == 386 and chapters[1].title == "Group 2 Chapter 386", "explicit 'Chapter N' beats misparsed number")
check(chapters[6].number == 1 and chapters[1].date_upload == 1795921732, "number and ms -> s upload date")
check(type(chapters[1].id) == "string" and chapters[1].url:find("^https://mangapill.com/"), "chapter id string, web url")
local pages = A:pages(http, chapters[1])
check(#pages == 24 and pages[1].url == "http://kobo-server.lan:4567/api/v1/manga/1/chapter/405/page/0", "page URLs")
check(pages[1].headers.Authorization == c:authHeaders().Authorization, "page auth headers")
check(http.calls[#http.calls].variables.id == 405, "chapter id sent as Int")
check(not pcall(A.pages, A, http, { id = "../1", suwayomi_id = "../1" }), "invalid chapter id rejected")

-- A manga synced from a phone: only the Mihon URL is known. The server has
-- never seen it, so it is added through a one-manga backup upload.
do
    local created, status_polls = false, 0
    local sh = stub({ MODERN,
        { "aboutServer", function() return { __http = { code = 200, body = '{"data":{"aboutServer":{"version":"v2.4"}}}',
            headers = { ["set-cookie"] = "JSESSIONID=abc; Path=/; HttpOnly, suwayomi-basic-csrf=tok; Path=/" } } } end },
        { "mangas(condition:{sourceId:$s,url:$u})", function(call)
            assert(call.variables.s == pill.id and call.variables.u == "/manga/9/synced")
            return { data = { mangas = { nodes = created and { { id = 77 } } or {} } } }
        end },
        { "MULTIPART mutation($b:Upload!){restoreBackup", function(call)
            created = true
            return { data = { restoreBackup = { id = "r1", status = { state = "IDLE" } } } }
        end },
        { "restoreStatus", function()
            status_polls = status_polls + 1
            return { data = { restoreStatus = { state = "SUCCESS" } } }
        end },
        { "fetchMangaAndChapters(input:{id:$id,fetchManga:false", function(call)
            assert(call.variables.id == 77); return "chapters_mangapill" end },
        { "chapters(condition:{url:$u})", function(call)
            return { data = { chapters = { nodes = {
                { id = 9001, manga = { sourceId = "123" } },
                { id = 404, manga = { sourceId = pill.id } } } } } }
        end },
        { "fetchChapterPages", "pages" },
    })
    local sc = Suwayomi.new(sh, CFG)
    local SA = sc:makeSource(pill)
    local synced = { id = "/manga/9/synced", title = "Synced on the phone" }
    local list = SA:chapters(sh, synced)
    local up
    for _, call in ipairs(sh.calls) do if call.multipart then up = call end end
    check(up and up.headers.Cookie == "JSESSIONID=abc; suwayomi-basic-csrf=tok"
        and up.headers.Authorization == sc:authHeaders().Authorization, "upload echoes the CSRF session cookies")
    local Backup = dofile(repo .. "/plugins/mangalibrary.koplugin/backup.lua")
    local file = up.multipart:match('filename="[^"]*"\r\nContent%-Type: application/octet%-stream\r\n\r\n(.*)\r\n%-%-')
    local bk = Backup.decode(file)
    check(#bk.backupManga == 1 and bk.backupManga[1].url == "/manga/9/synced" and bk.backupManga[1].favorite == false
        and bk.backupManga[1].source == pill.id, "upload holds just that manga, not as a favourite")
    check(synced.suwayomi_id == "77" and status_polls == 1 and #list == 6, "created, then chapters by the new id")
    -- Chapter known only by URL (queue item from an older list): looked up within this source.
    local pg = SA:pages(sh, { id = "/chapters/1-20385000/berserk-chapter-385" })
    check(#pg > 0 and sh.calls[#sh.calls].variables.id == 404, "chapter URL resolved within the source")
end
local jc = Suwayomi.new(http, { url = CFG.url, username = "reader", password = "x", page_format = "image/jpeg", direct_images = false })
local jp = jc:pageList("405")
check(jp[1].url:find("?format=image%2Fjpeg", 1, true) and http.calls[#http.calls].variables.f == "image/jpeg",
    "server-side JPEG conversion")

local ac = Suwayomi.new(http, { url = CFG.url, username = "reader", password = "x", avif_proxy = true })
local ap = ac:pageList("405")
check(ap[1].url == "http://kobo-server.lan:4567/jpeg/api/v1/manga/1/chapter/405/page/0"
    and ap[1].fallback_urls[1] == "http://kobo-server.lan:4567/api/v1/manga/1/chapter/405/page/0", "AVIF proxy URL, direct as fallback")
check(ac:_item({ id = 1, title = "x", url = "/m", thumbnailUrl = "/api/v1/manga/1/thumbnail" }).cover_url
    == "http://kobo-server.lan:4567/jpeg/api/v1/manga/1/thumbnail", "covers through the AVIF proxy")
check(ac:imageUrl("https://cdn.test/x.jpg") == "https://cdn.test/x.jpg", "outside images untouched")
check(pages[1].fallback_urls == nil, "no proxy unless configured")

local D = c:makeSource(dex, { filters = true })
check(D.filters and #D.filters == 11, "MangaDex filters mapped")
local byname = {}
for _, f in ipairs(D.filters) do byname[f.name] = f end
local sort = byname.Sort
check(sort.type == "select" and #sort.options == 16 and sort.options[1][2] == "0:desc", "sort filter -> select")
check(byname.Genre.type == "multi" and #byname.Genre.options == 48, "tri-state group -> multi with exclude options")
check(byname["Content rating"].type == "multi", "checkbox group -> multi")
D:search(http, "", 1, { [sort.key] = "2:asc", [byname.Genre.key] = { "0+", "3-" },
    [byname["Content rating"].key] = { "1" } })
local f = http.calls[#http.calls].variables.f
check(http.calls[#http.calls].variables.t == "SEARCH" and #f == 4, "filters force SEARCH")
local seen = {}
for _, ch in ipairs(f) do
    if ch.sortState then seen.sort = ch.position == sort._pos and ch.sortState.index == 2 and ch.sortState.ascending end
    if ch.groupChange and ch.groupChange.triState == "INCLUDE" then seen.inc = ch.groupChange.position == 0 end
    if ch.groupChange and ch.groupChange.triState == "EXCLUDE" then seen.exc = ch.groupChange.position == 3 end
    if ch.groupChange and ch.groupChange.checkBoxState then seen.cb = ch.groupChange.position == 1 end
end
check(seen.sort and seen.inc and seen.exc and seen.cb, "FilterChangeInput encoding")
local dc = D:chapters(http, { id = "/manga/138", suwayomi_id = "138" })
check(#dc == 5 and dc[1].number == 5 and dc[1].scanlator == "In Cnnuy We Thrust"
    and dc[5].date_upload == 1793349971, "MangaDex chapters")

-- Filter mapping of simple filter kinds
local mapped = Suwayomi.mapFilters({
    { __typename = "SelectFilter", name = "Type", selectDefault = 1, values = { "A", "B" } },
    { __typename = "CheckBoxFilter", name = "Completed", checkDefault = true },
    { __typename = "TriStateFilter", name = "Adult", triDefault = "EXCLUDE" },
    { __typename = "HeaderFilter", name = "Note" },
    { __typename = "TextFilter", name = "Author", textDefault = "" },
})
check(#mapped == 3 and mapped[1].default == 2 and mapped[2].default == 2 and mapped[3].default == 3, "simple filters + defaults")
local changes = Suwayomi.filterChanges(mapped, { f0 = "1", f1 = "false", f2 = "INCLUDE" })
check(changes[1].selectState == 1 and changes[2].checkBoxState == false and changes[3].triState == "INCLUDE"
    and changes[3].position == 2, "simple filter changes")
check(Suwayomi.filterChanges(mapped, {}) == nil and Suwayomi.filterChanges(nil, { f0 = "1" }) == nil, "no changes")

-- Details/chapters fall back to the server cache when the source fails
http = stub({ MODERN,
    { "fetchMangaAndChapters", { errors = { { message = "Exception while fetching data (/x) : HTTP 503" } } } },
    { "manga(id:$id)", function()
        local m = copy(fixture("details_mangapill").data.fetchMangaAndChapters.manga)
        return { data = { manga = m } }
    end },
    { "chapters(condition", function()
        return { data = { chapters = { nodes = fixture("chapters_mangapill").data.fetchMangaAndChapters.chapters } } }
    end },
})
c = Suwayomi.new(http, CFG)
d = c:manga("1", true)
check(d.title == "Berserk" and d.stale == true, "details fallback to cached manga")
check(#c:chapterList("1", true) == 6, "chapter fallback to cached list")

-- Extensions and repositories ------------------------------------------------
local ext_fixture = fixture("extensions")
ext_fixture.data.fetchExtensions.extensions[3].hasUpdate = true
ext_fixture.data.fetchExtensions.extensions[3].isInstalled = true
local patches = {}
http = stub({ MODERN,
    { "fetchExtensions", ext_fixture },
    { "updateExtension(input", function(call)
        patches[#patches + 1] = call.variables
        return call.variables.p.uninstall and "uninstall" or "install"
    end },
})
c = Suwayomi.new(http, CFG)
local exts = c:extensions()
check(#exts == 6 and exts[1].has_update and exts[1].installed, "updates sorted first")
local nsfw = 0
for _, e in ipairs(exts) do if e.nsfw then nsfw = nsfw + 1 end end
check(nsfw == 1, "NSFW flag from contentWarning")
local mp
for _, e in ipairs(exts) do if e.pkg == "eu.kanade.tachiyomi.extension.en.mangapill" then mp = e end end
check(mp and mp.name == "MangaPill" and mp.version == "1.6.1" and mp.version_code == 106001 and mp.lang == "en"
    and mp.pkgName == mp.pkg and mp.repo:find("keiyoushi", 1, true), "extension fields")
check(mp.icon_url == "http://kobo-server.lan:4567/api/v1/extension/icon/eu.kanade.tachiyomi.extension.en.mangapill", "extension icon")
local hidden = Suwayomi.new(http, { url = CFG.url, include_nsfw = false })
check(#hidden:extensions() == 5, "include_nsfw=false hides NSFW extensions")
local inst = c:installExtension("eu.kanade.tachiyomi.extension.en.mangapill")
check(inst.installed and patches[1].p.install == true and patches[1].id == "eu.kanade.tachiyomi.extension.en.mangapill", "install")
check(c:uninstallExtension("eu.kanade.tachiyomi.extension.en.mangapill") and patches[2].p.uninstall == true, "uninstall")
check(not pcall(c.installExtension, c, "bad pkg; drop"), "package name validated")

local stores = {}
http = stub({ MODERN,
    { "extensionStores{", function()
        local nodes = {}
        for _, u in ipairs(stores) do nodes[#nodes + 1] = { indexUrl = u, name = "S", badgeLabel = "S", isLegacy = false } end
        return { data = { extensionStores = { nodes = nodes } } }
    end },
    { "addExtensionStore", function(call)
        local u = call.variables.u:gsub("index%.min%.json$", "index.pb")
        local present = false
        for _, s in ipairs(stores) do present = present or s == u end
        if not present then stores[#stores + 1] = u end
        return { data = { addExtensionStore = { extensionStore = { indexUrl = u, name = "S" } } } }
    end },
    { "removeExtensionStore", function(call)
        for i, s in ipairs(stores) do if s == call.variables.u then table.remove(stores, i) end end
        return { data = { removeExtensionStore = { extensionStore = { indexUrl = call.variables.u } } } }
    end },
})
c = Suwayomi.new(http, CFG)
stores = { "https://old.example/index.pb" }
local after = c:setRepos({ Suwayomi.KEIYOUSHI_REPO })
check(#after == 1 and after[1] == "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb", "setRepos adds and removes")
local n = #http.calls
check(#c:setRepos({ Suwayomi.KEIYOUSHI_REPO, after[1] }) == 1, "setRepos idempotent")
local added = 0
for i = n + 1, #http.calls do if http.calls[i].query:find("addExtensionStore", 1, true) then added = added + 1 end end
check(added == 1, "canonical URL is not re-added")
check(not pcall(c.setRepos, c, { "http://insecure.example/index.json" }), "https-only repositories")
local urls, detail = c:repos()
check(#urls == 1 and detail[1].url == urls[1], "repos detail")

-- Legacy schema (Suwayomi v2.0-v2.2): settings.extensionRepos, isNsfw, fetchManga/fetchChapters
local legacy_repos = { "https://a.example/index.min.json" }
http = stub({
    { "__type(name:\"Mutation\")", { data = { __type = { fields = {
        { name = "fetchManga" }, { name = "fetchChapters" }, { name = "fetchExtensions" }, { name = "setSettings" } } } } } },
    { "setSettings", function(call)
        legacy_repos = call.variables.r
        return { data = { setSettings = { settings = { extensionRepos = legacy_repos } } } }
    end },
    { "settings{extensionRepos}", function() return { data = { settings = { extensionRepos = legacy_repos } } } end },
    { "sources{nodes", function(call)
        check(call.query:find("isNsfw", 1, true) and not call.query:find("contentWarning", 1, true), "legacy source fields")
        return { data = { sources = { nodes = { { id = "123", name = "Old", lang = "en", displayName = "Old (EN)",
            iconUrl = "/api/v1/extension/icon/old.apk", supportsLatest = false, isConfigurable = false, isNsfw = true } } } } }
    end },
    { "fetchExtensions", function(call)
        check(call.query:find("versionCode ", 1, true) and call.query:find(" repo", 1, true), "legacy extension fields")
        return { data = { fetchExtensions = { extensions = { { pkgName = "a.b", name = "Old", lang = "en", versionName = "1.4.2",
            versionCode = 42, isInstalled = true, hasUpdate = false, isObsolete = false, isNsfw = false, iconUrl = "/i", repo = "r" } } } } }
    end },
    { "fetchManga(input", function() return { data = { fetchManga = { manga = { id = 7, title = "Legacy", url = "/m",
        genre = {}, status = "COMPLETED" } } } } end },
    { "fetchChapters(input", function() return { data = { fetchChapters = { chapters = {
        { id = 1, name = "Ch. 1", chapterNumber = 1, uploadDate = "0", sourceOrder = 1 },
        { id = 2, name = "Extra", chapterNumber = -1, uploadDate = "1700000000000", sourceOrder = 2 } } } } } end },
})
c = Suwayomi.new(http, CFG)
local ls = c:sources()
check(#ls == 1 and ls[1].nsfw == true and ls[1].content_warning == "nsfw", "legacy isNsfw")
check(c:extensions()[1].version_code == 42, "legacy versionCode")
check(c:addRepo("https://b.example/index.min.json") and #legacy_repos == 2, "legacy addRepo via setSettings")
check(#c:setRepos({ "https://b.example/index.min.json" }) == 1 and legacy_repos[1]:find("b.example", 1, true), "legacy setRepos")
check(c:manga("7", true).status == "completed", "legacy fetchManga")
local lc = c:chapterList("7", true)
check(lc[1].id == "2" and lc[1].number == nil and lc[1].date_upload == 1700000000 and lc[2].date_upload == nil,
    "legacy fetchChapters, -1 -> nil, 0 date -> nil")

-- Preferences ----------------------------------------------------------------
http = stub({ { "updateSourcePreference", function(call)
        check(call.variables.c.position == 2 and call.variables.c.switchState == true
            and call.variables.s == "2499283573021220255", "preference change input")
        return "preference_set"
    end }, { "preferences{", "preferences" } })
c = Suwayomi.new(http, CFG)
local prefs = c:preferences(dex.id)
check(#prefs == 12 and prefs[3].type == "switch" and prefs[3].title == "Data saver" and prefs[3].value == false, "preferences")
check(prefs[1].type == "list" and #prefs[1].options > 0 and prefs[9].type == "multi"
    and type(prefs[9].value) == "table", "list/multi preferences")
local updated = c:setPreference(dex.id, prefs[3], true)
check(updated[3].value == true, "preference updated")

-- Library import -----------------------------------------------------------------
http = stub({ { "mangas(condition:{inLibrary:true})", "library" }, { "categories{nodes", "categories" },
    { "updateManga(", function(call) return { data = { updateManga = { manga = { id = 1, inLibrary = call.variables.v } } } } end },
    { "updateChapters(", function(call)
        check(call.variables.ids[1] == 405 and call.variables.r == true, "updateChapters variables")
        return { data = { updateChapters = { chapters = { { id = 405 } } } } }
    end } })
c = Suwayomi.new(http, CFG)
local lib = c:library({ chapters = true })
local e = lib.entries[1]
check(#lib.entries == 1 and #lib.categories == 1, "library entries and categories")
check(e.key == "suwayomi:8448310129093543312:1" and e.source == "suwayomi:8448310129093543312"
    and e.favorite and e.manga.title == "Berserk", "library entry follows CONTRACT key format")
check(e.date_added == 1795921844 and e.unread == 403 and e.source_name == "MangaPill (EN)", "library metadata")
check(#e.chapters == 4 and e.chapters[1].id == "405" and e.read["405"] and not e.read["404"], "library read state")
check(c:setInLibrary("1", true) == true and c:setInLibrary("1", false) == false, "setInLibrary")
check(c:setChaptersRead({ "405" }, true), "setChaptersRead")

-- Global search keeps going when one source fails
http = stub({ MODERN, { "sources{nodes", "sources" },
    { "fetchSourceManga", function(call)
        if call.variables.s == dex.id then return { errors = { { message = "Exception while fetching data (/f) : HTTP 403" } } } end
        return "search_mangapill"
    end } })
c = Suwayomi.new(http, CFG)
local progress = 0
local gs = c:globalSearch("solo", { "suwayomi:" .. pill.id, dex.id }, { on_progress = function() progress = progress + 1 end })
check(#gs == 2 and #gs[1].items == 8 and gs[1].name == "MangaPill (EN)" and gs[1].adapter_id == "suwayomi:" .. pill.id, "global search results")
check(gs[2].error and gs[2].error:find("403", 1, true) and #gs[2].items == 0 and progress == 2, "global search error isolation")

-- installForSource: install exactly the extension behind a Mihon source id
do
    local installed = {}
    local function src_rows()
        local rows = { { id = pill.id, name = "MangaPill", lang = "en", displayName = "MangaPill (EN)" } }
        if installed["eu.x.all.nhentaix"] then rows[#rows + 1] = { id = "999", name = "NHentai", lang = "all" } end
        if installed["eu.x.all.nhentai"] then rows[#rows + 1] = { id = "3122156392225024195", name = "NHentai", lang = "en" } end
        return { data = { sources = { nodes = rows } } }
    end
    local ext_rows = { data = { fetchExtensions = { extensions = {
        { pkgName = "eu.x.all.nhentaicom", name = "nHentai.com (unoriginal)", lang = "all", isInstalled = false },
        { pkgName = "eu.x.all.nhentaix", name = "NHentai", lang = "all", isInstalled = false },
        { pkgName = "eu.x.all.nhentai", name = "NHentai", lang = "en", isInstalled = false },
    } } } }
    local ih = stub({ MODERN,
        { "{sources{nodes", src_rows },
        { "fetchExtensions", function() return copy(ext_rows) end },
        { "updateExtension", function(call)
            local pkg, p = call.variables.id, call.variables.p
            installed[pkg] = p.install and true or nil
            return { data = { updateExtension = { extension = { pkgName = pkg, name = "NHentai", lang = "all",
                isInstalled = p.install == true } } } }
        end },
    })
    local ic = Suwayomi.new(ih, CFG)
    local list, ext = ic:installForSource("3122156392225024195", "NHentai", "en", ih)
    check(ext and ext.pkg == "eu.x.all.nhentai" and #list == 2 and not installed["eu.x.all.nhentaicom"],
        "installs the same-name extension in the source's language, never the 'unoriginal' copies")
    installed = {}
    local list2, ext2 = ic:installForSource("3122156392225024195", "NHentai", "fr", ih)
    check(ext2 and ext2.pkg == "eu.x.all.nhentai" and not installed["eu.x.all.nhentaix"],
        "an extension without that source id is removed again")
    local already = ic:installForSource(pill.id, "MangaPill", "en", ih)
    check(#already >= 1, "already installed: nothing to do")
    local ok, err = pcall(ic.installForSource, ic, "42", "Hitomi", "all", ih)
    check(not ok and tostring(err):find("No extension for Hitomi", 1, true), "missing extension: clear message")
end

-- makeSources
http = stub({ MODERN, { "sources{nodes", "sources" } })
c = Suwayomi.new(http, CFG)
local en = c:makeSources({ "en" })
check(#en == 3, "makeSources language filter keeps en + all")

print(string.format("PASS suwayomi: %d checks", count))
