-- LIVE check against a running Suwayomi-Server (not part of run.py).
--   cd ~/Projects/koreader-refs/runtime/lib/koreader
--   SUWAYOMI_URL=http://127.0.0.1:4567 SUWAYOMI_USER=kobo SUWAYOMI_PASS=... \
--   SUWAYOMI_CAPTURE=/tmp/capture.json \
--   SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv <repo>/tools/manga-tests/suwayomi_live.lua <repo>
-- Installs extensions on that server. SUWAYOMI_CAPTURE records every GraphQL
-- exchange (used to build the offline fixtures).
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local HERE = repo .. "/plugins/mangalibrary.koplugin/"
local HTTP = dofile(HERE .. "http.lua")
local Suwayomi = dofile(HERE .. "suwayomi.lua")
local json = require("dkjson")
local socket = require("socket")

local started = socket.gettime()
local function step(fmt, ...)
    io.stdout:write(string.format("[live %6.1fs] ", socket.gettime() - started) .. string.format(fmt, ...) .. "\n")
    io.stdout:flush()
end
local passed = 0
local function check(cond, msg)
    if not cond then error("FAIL: " .. msg, 2) end
    passed = passed + 1
    step("PASS %s", msg)
end

local real = HTTP.new()
local capture_path = os.getenv("SUWAYOMI_CAPTURE")
local captured = {}
local function save_capture()
    if not capture_path then return end
    local f = assert(io.open(capture_path, "w"))
    f:write(json.encode(captured, { indent = true }))
    f:close()
end
-- Recording proxy: same interface as http.lua for request/download.
local http = setmetatable({}, { __index = function(_, k)
    local v = real[k]
    if type(v) == "function" then return function(_, ...) return v(real, ...) end end
    return v
end })
function http:request(opts)
    local t0 = socket.gettime()
    local res = real:request(opts)
    if opts.url:find("/api/graphql", 1, true) then
        local req = json.decode(opts.body or "{}") or {}
        captured[#captured + 1] = { query = req.query, variables = req.variables,
            code = type(res) == "table" and res.code or 200,
            body = type(res) == "table" and res.body or res }
        save_capture() -- incremental: a crash keeps what we have
        step("  graphql %s (%.1fs, %d bytes)", (req.query or ""):match("^%s*(%a*[^%(%{]*)") or "?",
            socket.gettime() - t0, #(type(res) == "table" and res.body or res or ""))
    end
    return res
end

local cfg = { url = os.getenv("SUWAYOMI_URL") or "http://127.0.0.1:4567",
    username = os.getenv("SUWAYOMI_USER"), password = os.getenv("SUWAYOMI_PASS"),
    auth_mode = os.getenv("SUWAYOMI_AUTH_MODE") }
local client = Suwayomi.new(http, cfg)
local tmp = os.getenv("SUWAYOMI_TMP") or "/tmp"

-- 1. server
local about = client:about()
step("server %s %s (%s)", tostring(about.name), tostring(about.version), tostring(about.build_type))
check(about.name == "Suwayomi-Server" and about.version, "aboutServer")
check(client:schema().stores ~= nil, "schema probe")

-- wrong credentials give a readable error
if cfg.username then
    local bad = Suwayomi.new(real, { url = cfg.url, username = cfg.username, password = "definitely-wrong",
        auth_mode = cfg.auth_mode })
    local ok, err = pcall(bad.about, bad)
    step("wrong password error: %s", tostring(err))
    check(not ok and tostring(err):find("rejected the login", 1, true), "wrong password is reported as a login problem")
end

-- 2. repositories
local repos = client:setRepos({ Suwayomi.KEIYOUSHI_REPO })
step("repos: %s", table.concat(repos, ", "))
check(#repos == 1, "setRepos to Keiyoushi")
local again = client:setRepos({ Suwayomi.KEIYOUSHI_REPO, repos[1] })
check(#again == 1 and again[1] == repos[1], "setRepos is idempotent with canonical URL")

-- 3. extensions
local exts = client:extensions()
step("extensions: %d", #exts)
check(#exts > 100, "extension list from repository")
local wanted = { "eu.kanade.tachiyomi.extension.en.mangapill", "eu.kanade.tachiyomi.extension.all.mangadex" }
local by_pkg = {}
for _, e in ipairs(exts) do by_pkg[e.pkg] = e end
for _, pkg in ipairs(wanted) do
    local e = assert(by_pkg[pkg], "missing " .. pkg)
    step("extension %s v%s lang=%s installed=%s cw=%s icon=%s", e.name, tostring(e.version), e.lang,
        tostring(e.installed), e.content_warning, tostring(e.icon_url))
    if not e.installed then
        local t0 = socket.gettime()
        local inst = client:installExtension(pkg)
        step("installed %s in %.1fs", pkg, socket.gettime() - t0)
        check(inst.installed, "install " .. pkg)
    end
end

-- icon via server
local icon_path = tmp .. "/suwayomi-live-icon.bin"
local ctype = http:download(by_pkg[wanted[1]].icon_url, icon_path, client:authHeaders(), 2 * 1024 * 1024, nil, { allow_http = true })
step("icon content-type %s", tostring(ctype))
check(tostring(ctype):find("image", 1, true), "extension icon served")

-- 4. sources
local sources = client:sources()
step("sources: %d", #sources)
local pill, dex
for _, s in ipairs(sources) do
    step("  source %s %s [%s] latest=%s nsfw=%s pkg=%s", s.id, s.display_name, s.lang,
        tostring(s.supports_latest), tostring(s.nsfw), tostring(s.pkg))
    if s.pkg == wanted[1] then pill = s end
    if s.pkg == wanted[2] and s.lang == "en" then dex = s end
end
check(pill and dex, "installed sources are listed")

local function magic(path)
    local f = assert(io.open(path, "rb"))
    local head = f:read(12) or ""
    local size = f:seek("end")
    f:close()
    if head:sub(1, 3) == "\255\216\255" then return "jpeg", size end
    if head:sub(1, 8) == "\137PNG\r\n\26\n" then return "png", size end
    if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then return "webp", size end
    if head:sub(1, 3) == "GIF" then return "gif", size end
    return "unknown:" .. head:gsub("[^%w]", "."), size
end

local function exercise(src, query)
    local adapter = client:makeSource(src, { filters = true })
    step("adapter %s '%s' filters=%d", adapter.id, adapter.name, #(adapter.filters or {}))
    check(adapter.id == "suwayomi:" .. src.id and adapter.version == 1, "adapter identity " .. adapter.name)
    local pop = adapter:popular(http, 1)
    step("popular: %d items, has_next=%s; first=%s cover=%s", #pop.items, tostring(pop.has_next),
        pop.items[1] and pop.items[1].title or "-", pop.items[1] and tostring(pop.items[1].cover_url) or "-")
    check(#pop.items > 0, adapter.name .. " popular")
    if adapter.supports_latest then
        local lat = adapter:latest(http, 1)
        check(#lat.items > 0, adapter.name .. " latest")
    end
    local found = adapter:search(http, query, 1)
    step("search '%s': %d items", query, #found.items)
    check(#found.items > 0, adapter.name .. " search")
    -- cover through the server
    local cover = tmp .. "/suwayomi-live-cover.bin"
    http:download(pop.items[1].cover_url, cover, pop.items[1].cover_headers, 8 * 1024 * 1024, nil, { allow_http = true })
    local ck, csize = magic(cover)
    step("cover %s %d bytes", ck, csize)
    check(not ck:find("unknown"), adapter.name .. " cover image")
    -- details / chapters: walk popular items until one has chapters
    for i = 1, math.min(#pop.items, 5) do
        local manga = pop.items[i]
        local d = adapter:details(http, manga)
        step("details '%s' author=%s status=%s genres=%d desc=%d chars", d.title, tostring(d.author),
            d.status, #d.genres, #(d.description or ""))
        check(d.id == manga.id and d.title, adapter.name .. " details")
        local chapters = adapter:chapters(http, manga)
        step("chapters: %d", #chapters)
        if #chapters > 0 then
            for j = 1, math.min(3, #chapters) do
                local c = chapters[j]
                step("  ch id=%s n=%s date=%s scan=%s order=%s '%s'", c.id, tostring(c.number),
                    c.date_upload and os.date("!%Y-%m-%d", c.date_upload) or "nil",
                    tostring(c.scanlator), tostring(c.source_order), c.title)
            end
            check(chapters[1].date_upload == nil or chapters[1].date_upload < os.time() + 86400 * 400,
                "date_upload in seconds")
            local pages = adapter:pages(http, chapters[1])
            step("pages: %d; first %s", #pages, pages[1].url)
            check(#pages > 0 and pages[1].url:find("/api/v1/manga/", 1, true), adapter.name .. " page URLs on server")
            local path = tmp .. "/suwayomi-live-page.bin"
            local t0 = socket.gettime()
            local ct = http:download(pages[1].url, path, pages[1].headers, 32 * 1024 * 1024, nil, { allow_http = true })
            local kind, size = magic(path)
            step("page 1: %s (%s) %d bytes in %.1fs", kind, tostring(ct), size, socket.gettime() - t0)
            check(not kind:find("unknown") and size > 1000, adapter.name .. " first page image bytes")
            return adapter, manga, chapters
        end
    end
    error("no manga with chapters in " .. adapter.name)
end

local pill_adapter, pill_manga, pill_chapters = exercise(pill, "solo")
check(pill_chapters[1].source_order > pill_chapters[#pill_chapters].source_order
    and (pill_chapters[1].number or 0) >= (pill_chapters[#pill_chapters].number or 0), "chapters newest first")
local dex_adapter, dex_manga, dex_chapters = exercise(dex, "frieren")

-- extension preferences (MangaDex: data saver)
local prefs = client:preferences(dex.id)
step("MangaDex preferences: %d", #prefs)
local saver
for _, p in ipairs(prefs) do
    step("  pref %d %s %s = %s", p.position, p.type, tostring(p.title), json.encode(p.value))
    if p.key and p.key:lower():find("datasaver", 1, true) then saver = p end
end
check(#prefs > 0, "source preferences listed")
if saver then
    local updated = client:setPreference(dex.id, saver, true)
    local now
    for _, p in ipairs(updated) do if p.key == saver.key then now = p.value end end
    check(now == true, "set data saver preference")
    local pages = dex_adapter:pages(http, dex_chapters[1])
    local path = tmp .. "/suwayomi-live-saver.bin"
    http:download(pages[1].url, path, pages[1].headers, 32 * 1024 * 1024, nil, { allow_http = true })
    local kind, size = magic(path)
    step("data-saver page 1: %s %d bytes", kind, size)
    client:setPreference(dex.id, saver, false)
end

-- page conversion to JPEG on the server (for WebP sources on old devices)
local jpeg_client = Suwayomi.new(http, { url = cfg.url, username = cfg.username, password = cfg.password,
    auth_mode = cfg.auth_mode, page_format = "image/jpeg" })
local jp = jpeg_client:pageList(pill_chapters[1].id)
local jpath = tmp .. "/suwayomi-live-page.jpg"
http:download(jp[1].url, jpath, jp[1].headers, 32 * 1024 * 1024, nil, { allow_http = true })
local jkind = magic(jpath)
step("converted page: %s %s", jkind, jp[1].url)
check(jkind == "jpeg", "page_format=image/jpeg conversion")

-- filters (MangaDex has select/sort/group filters)
if dex_adapter.filters and #dex_adapter.filters > 0 then
    local sel = {}
    for _, f in ipairs(dex_adapter.filters) do
        step("  filter %s %s %s (%d options)", f.key, f.type, tostring(f.name), #f.options)
        if f.type == "select" and f._kind == "sort" and not sel[f.key] then sel[f.key] = f.options[1][2] end
    end
    local r = dex_adapter:search(http, "", 1, sel)
    step("filtered search: %d items", #r.items)
    check(#r.items > 0, "search with mapped filters")
end

-- global search
local gs = client:globalSearch("one piece", { pill.id, dex.id })
check(#gs == 2 and (#gs[1].items > 0 or #gs[2].items > 0), "global search over two sources")

-- library import
check(client:setInLibrary(pill_manga.id, true), "add manga to server library")
local lib = client:library({ chapters = true })
step("library: %d entries, %d categories", #lib.entries, #lib.categories)
check(#lib.entries >= 1 and lib.entries[1].key:find("^suwayomi:"), "library import")
check(lib.entries[1].chapters and #lib.entries[1].chapters > 0, "library chapters")
check(client:setChaptersRead({ pill_chapters[1].id }, true), "mark chapter read on server")
lib = client:library({ chapters = true })
check(lib.entries[1].read[pill_chapters[1].id], "read state round trip")
check(client:setInLibrary(pill_manga.id, false) == false, "remove from server library")

-- cached extension list + uninstall/reinstall cycle
local cached = client:extensions({ cached = true })
check(#cached > 100, "cached extension list")
check(client:uninstallExtension(wanted[1]), "uninstall extension")
local after = client:sources()
local still = false
for _, s in ipairs(after) do if s.pkg == wanted[1] then still = true end end
check(not still, "uninstalled source disappears")
for _, e in ipairs(client:extensions({ cached = true })) do
    if e.has_update then
        step("update available for %s; updating", e.pkg)
        check(client:updateExtension(e.pkg).installed, "update extension")
        break
    end
end
save_capture()
step("ALL %d LIVE CHECKS PASSED against %s %s", passed, tostring(about.name), tostring(about.version))
