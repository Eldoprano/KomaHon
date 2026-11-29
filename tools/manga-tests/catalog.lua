-- Offline tests for the source catalog: shared HTML/date helpers, catalog
-- metadata + index.lua sync, contract-v2 behaviour of MangaDex/WeebCentral, and
-- a replay of every recorded live session in tools/manga-tests/fixtures/<id>/
-- (recording.lua + response files) plus optional hand-written extra.lua tests.
-- No network. Run (see run.py):
--   SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv tools/manga-tests/catalog.lua /path/to/koreader
require("setupkoenv")
local repo = assert(arg[1] or os.getenv("MANGA_REPO"), "Pass the repository path")
local plugin = repo .. "/plugins/mangalibrary.koplugin/"
local fixtures = repo .. "/tools/manga-tests/fixtures/"
local json = require("dkjson")
local H = dofile(plugin .. "sources/lib/html.lua")
local C = dofile(plugin .. "sources/lib/common.lua")

local count, failures = 0, {}
local function check(value, message)
    if not value then error(message or "check failed", 2) end
    count = count + 1
end
local function eq(actual, expected, message)
    if actual ~= expected then
        error((message or "mismatch") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
    count = count + 1
end
local function section(name, fn)
    local ok, err = pcall(fn)
    if ok then
        print("PASS " .. name)
    else
        print("FAIL " .. name .. ": " .. tostring(err))
        failures[#failures + 1] = name
    end
    io.stdout:flush()
end
local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

-- Stub HTTP client. `routes` maps "METHOD url" or "url" to a body string or
-- table (decoded JSON). Unknown URLs raise, which catches URL regressions.
local function stub(routes)
    local http = { calls = {} }
    local function lookup(method, url, body)
        http.calls[#http.calls + 1] = { method = method, url = url, body = body }
        local v = routes[method .. " " .. url .. (body and (" " .. body) or "")] or routes[method .. " " .. url]
            or routes[url]
        if v == nil then error("Unexpected request: " .. method .. " " .. url .. (body and (" body=" .. body) or ""), 0) end
        if type(v) == "function" then v = v(url, body) end
        return v
    end
    local function as_json(v)
        if type(v) == "string" then return assert(json.decode(v), "fixture is not JSON") end
        return v
    end
    function http:get(url) return lookup("GET", url) end
    function http:json(url) return as_json(lookup("GET", url)) end
    function http:json_opts(url, _, opts)
        opts = opts or {}
        return as_json(lookup(opts.method or "GET", url, opts.body))
    end
    function http:post_json(url, tbl) return as_json(lookup("POST", url, json.encode(tbl))) end
    function http:post_form(url, fields)
        -- Same encoding as http.lua's form_encode so recorded bodies match.
        local esc = require("socket.url").escape
        local keys = {}
        for k, v in pairs(fields) do keys[#keys + 1] = esc(tostring(k)) .. "=" .. esc(tostring(v)) end
        table.sort(keys)
        return lookup("POST", url, table.concat(keys, "&"))
    end
    function http:request(opts)
        local v = lookup(opts.method or (opts.body and "POST" or "GET"), opts.url, opts.body)
        if opts.full then return { body = v, code = 200, headers = {} } end
        return v
    end
    return http
end

---------------------------------------------------------------- helpers
section("html helpers", function()
    eq(H.decode("A &amp; B &#39;x&#x27; &eacute; &hellip;"), "A & B 'x' é …", "entities")
    eq(H.decode("?a=1&times=2&amp;b"), "?a=1&times=2&b", "named entity needs ;")
    eq(H.decode("&#128512;"), "\240\159\152\128", "astral code point")
    eq(H.clean("  <b>Hello</b>\n <i>world</i> &nbsp; "), "Hello world", "clean")
    eq(H.clean("a<br>b<p>c</p>d", true), "a\nb c\nd", "keep lines")
    eq(H.absolute("https://x.test/a/b.html", "c.jpg"), "https://x.test/a/c.jpg", "relative")
    eq(H.absolute("https://x.test/a/b", "/c"), "https://x.test/c", "root relative")
    eq(H.absolute("https://x.test/", "//cdn.test/i.png"), "https://cdn.test/i.png", "protocol relative")
    eq(H.absolute("https://x.test/", "javascript:void(0)"), nil, "javascript")
    eq(H.absolute("https://x.test/", " https://y.test/a?b=1&amp;c=2 "), "https://y.test/a?b=1&c=2", "trim+decode")
    eq(H.path("https://x.test/manga/abc?x=1"), "/manga/abc?x=1", "path")
    eq(H.encode("a b&c/é"), "a%20b%26c%2F%C3%A9", "encode")
    eq(H.encode_form("a b"), "a+b", "form encode")
    local root = H.parse([[<html><script>var s = "<div class='item'>fake</div>";</script>
        <!-- <div class="item">comment</div> -->
        <div class="list"><div class="item a"><a href="/m/1" title="One &amp; Two">x</a>
        <img data-src="https://c.test/1.jpg" src="data:image/gif;base64,AAA"></div>
        <div class="item"><a href="/m/2">Two</a><img srcset="https://c.test/2.jpg 1x, https://c.test/2b.jpg 2x"></div></div>]])
    local items = root:select("div.item")
    eq(#items, 2, "scripts and comments stripped")
    eq(H.attr(H.first(items[1], "a"), "title"), "One & Two", "attribute decode")
    eq(H.img(H.first(items[1], "img")), "https://c.test/1.jpg", "lazy image")
    eq(H.img(H.first(items[2], "img")), "https://c.test/2.jpg", "srcset image")
    eq(H.text(H.first(items[2], "a")), "Two", "text")
    check(H.has_class(items[1], "a") and not H.has_class(items[2], "a"), "has_class")
    eq(H.between("<b>x</b><b>y</b>", "<b>", "</b>"), "x", "between")
    eq(#H.chunks("<b>x</b><b>y</b>", "<b>", "</b>"), 2, "chunks")
    eq(H.slice("aaa<main>bbb</main>ccc", "<main>", "</main>"), "<main>bbb", "slice")
    local n = 0
    for attrs in H.tags([[<img class="p" src="1.jpg"><img class='x' src='2.jpg'><img class="p" data-src=3.jpg>]], "img", 'class="p"') do
        n = n + 1
        if n == 1 then eq(H.attr_of(attrs, "src"), "1.jpg", "attr_of double") end
        if n == 2 then eq(H.attr_of(attrs, "data-src"), "3.jpg", "attr_of bare") end
    end
    eq(n, 2, "tags filter")
    check(H.blocked("<html><head><title>Just a moment...</title>"), "CF challenge")
    check(H.blocked("Sorry, you have been blocked"), "CF block")
    check(not H.blocked("<html>" .. string.rep("x", 40000)
        .. "<script src='/cdn-cgi/challenge-platform/scripts/jsd/main.js'></script>"), "beacon is not a block")
    check(not pcall(H.check, "<title>Just a moment...</title>", "X"), "check raises")
end)

section("date, number and status helpers", function()
    local now = C.utc(2026, 11, 28, 12, 0, 0)
    eq(C.utc(1970, 1, 1), 0, "epoch")
    eq(C.utc(2000, 3, 1), 951868800, "leap year")
    eq(C.date("2024-01-02"), 1704153600, "ISO date")
    eq(C.date("2024-01-02T03:04:05Z"), 1704164645, "ISO datetime")
    eq(C.date("2024-01-02T03:04:05.123+01:00"), 1704164645 - 3600, "ISO offset")
    eq(C.date("Jan 02, 2024"), 1704153600, "Mon DD, YYYY")
    eq(C.date("January 2, 2024"), 1704153600, "Month D, YYYY")
    eq(C.date("2 Jan 2024"), 1704153600, "D Mon YYYY")
    eq(C.date("Jan-02-2024"), 1704153600, "Mon-DD-YYYY")
    eq(C.date("02-Jan-24"), 1704153600, "DD-Mon-YY")
    eq(C.date("01/02/2024"), 1704153600, "mdy")
    eq(C.date("02/01/2024", "dmy"), 1704153600, "dmy")
    eq(C.date("2024/01/02"), 1704153600, "Y/M/D")
    eq(C.date("Jan 02,2024 10:20 PM"), 1704153600 + 22 * 3600 + 20 * 60, "12h time")
    eq(C.date("3 hours ago", nil, now), now - 3 * 3600, "relative hours")
    eq(C.date("a day ago", nil, now), now - 86400, "relative article")
    eq(C.date("2 mins ago", nil, now), now - 120, "relative mins")
    eq(C.date("Yesterday", nil, now), now - 86400, "yesterday")
    eq(C.date("garbage"), nil, "unknown")
    eq(C.chapter_number("Chapter 12.5: Title"), 12.5, "chapter")
    eq(C.chapter_number("Vol.2 Ch.15"), 15, "ch.")
    eq(C.chapter_number("Episode 3"), 3, "episode")
    eq(C.chapter_number("Watch 5 things"), nil, "word boundary")
    eq(C.chapter_number("Season 2 Chapter 1"), nil, "season")
    eq(C.chapter_number("42"), 42, "bare")
    eq(C.status("Ongoing"), "ongoing", "ongoing")
    eq(C.status("Completed"), "completed", "completed")
    eq(C.status("On Hiatus"), "hiatus", "hiatus")
    eq(C.status("Dropped"), "cancelled", "cancelled")
    eq(C.status(nil), "unknown", "unknown")
    eq(C.image_kind("\255\216\255\224"), "jpeg", "jpeg")
    eq(C.image_kind("\137PNG\r\n\26\n...."), "png", "png")
    eq(C.image_kind("RIFF....WEBPVP8 "), "webp", "webp")
    eq(C.image_kind("<html>"), nil, "html is not an image")
end)

---------------------------------------------------------------- metadata
local catalog_files = {}
do
    local p = assert(io.popen("ls -1 '" .. plugin .. "catalog/'"))
    for name in p:lines() do
        if name:match("^[%w_%-]+%.lua$") and name ~= "index.lua" then catalog_files[#catalog_files + 1] = name end
    end
    p:close()
    table.sort(catalog_files)
end
local all_sources = {}

section("catalog metadata and index.lua", function()
    local index = dofile(plugin .. "catalog/index.lua")
    local by_file = {}
    for _, e in ipairs(index) do by_file[e.file] = e end
    eq(#index, #catalog_files, "index.lua lists every catalog file (run gen_catalog_index.lua)")
    local ids = {}
    local function validate(src, where)
        check(type(src) == "table", where .. " returns a table")
        check(type(src.id) == "string" and src.id:match("^[a-z0-9_.-]+$"), where .. " id")
        check(not ids[src.id], "duplicate id " .. src.id)
        ids[src.id] = true
        check(type(src.name) == "string" and src.name ~= "", where .. " name")
        check(type(src.lang) == "string" and src.lang ~= "", where .. " lang")
        check(type(src.version) == "number" and src.version >= 1 and src.version % 1 == 0, where .. " version")
        check(src.nsfw == nil or type(src.nsfw) == "boolean", where .. " nsfw")
        check(type(src.base_url) == "string" and src.base_url:match("^https://"), where .. " base_url")
        check(type(src.description) == "string" and src.description ~= "", where .. " description")
        check(src.icon_url == nil or src.icon_url:match("^https://"), where .. " icon_url")
        for _, fn in ipairs({ "popular", "search", "chapters", "pages" }) do
            check(type(src[fn]) == "function", where .. " implements " .. fn)
        end
        if src.supports_latest then check(type(src.latest) == "function", where .. " latest") end
        for _, f in ipairs(src.filters or {}) do
            check(type(f.key) == "string" and type(f.name) == "string", where .. " filter key/name")
            check(f.type == "select" or f.type == "multi" or f.type == "text" or f.type == "toggle", where .. " filter type")
            if f.type ~= "text" and f.type ~= "toggle" then
                check(type(f.options) == "table" and #f.options > 0, where .. " filter options")
                for _, o in ipairs(f.options) do
                    check(type(o[1]) == "string" and type(o[2]) == "string", where .. " filter option pair")
                end
            end
        end
    end
    for _, file in ipairs({ "mangadex.lua", "weebcentral.lua" }) do
        local src = dofile(plugin .. "sources/" .. file)
        validate(src, "sources/" .. file)
        all_sources[src.id] = src
    end
    for _, file in ipairs(catalog_files) do
        local src = dofile(plugin .. "catalog/" .. file)
        validate(src, "catalog/" .. file)
        check(src.icon_url, file .. " has icon_url")
        local e = by_file[file]
        check(e, file .. " missing from index.lua")
        eq(e.id, src.id, file .. " index id")
        eq(e.name, src.name, file .. " index name")
        eq(e.lang, src.lang, file .. " index lang")
        eq(e.version, src.version, file .. " index version")
        eq(e.nsfw, src.nsfw and true or false, file .. " index nsfw")
        eq(e.description, src.description, file .. " index description")
        eq(e.broken_reason, src.broken_reason, file .. " index broken_reason")
        all_sources[src.id] = src
    end
end)

---------------------------------------------------------------- MangaDex v2
section("MangaDex contract v2 and languages", function()
    local id = "a1c7c817-4e59-43b7-9365-09675a149a6f"
    for _, case in ipairs({ { "mangadex", "en" }, { "mangadex_es_la", "es-la" }, { "mangadex_pt_br", "pt-br" },
        { "mangadex_fr", "fr" }, { "mangadex_de", "de" }, { "mangadex_it", "it" }, { "mangadex_es", "es" } }) do
        local src = assert(all_sources[case[1]], case[1])
        local seen
        local http = stub({})
        function http:json_opts(url, headers)
            seen = url
            check(headers and headers["User-Agent"] and not headers["User-Agent"]:find("Mozilla", 1, true),
                "MangaDex must not send a browser UA")
            return { result = "ok", total = 1, data = { { id = id, attributes = {
                title = { ja = "J" }, altTitles = { { [case[2]] = "Local" }, { en = "English" } } },
                relationships = { { type = "cover_art", attributes = { fileName = "c.jpg" } } } } } }
        end
        local r = src:popular(http, 1)
        eq(r.items[1].title, "Local", case[1] .. " localized alt title")
        check(seen:find("availableTranslatedLanguage%5B%5D=" .. case[2], 1, true), case[1] .. " language param")
        check(seen:find("order%5BfollowedCount%5D=desc", 1, true), "popular order")
        check(r.items[1].cover_headers["User-Agent"], "cover headers")
        src:latest(http, 2)
        check(seen:find("order%5BlatestUploadedChapter%5D=desc", 1, true) and seen:find("offset=32", 1, true), "latest")
    end
    local dex = all_sources.mangadex
    local url
    local http = stub({})
    function http:json_opts(u) url = u; return { result = "ok", total = 0, data = {} } end
    dex:search(http, "", 1, { sort = "rating", rating = { "safe" }, status = "completed",
        demographic = "seinen", genre = { "391b0423-d847-456f-aff0-8b0cfc03066b", "bad id!" } })
    check(url:find("order%5Brating%5D=desc", 1, true), "sort filter")
    check(url:find("contentRating%5B%5D=safe", 1, true) and not url:find("suggestive", 1, true), "rating filter")
    check(url:find("status%5B%5D=completed", 1, true), "status filter")
    check(url:find("publicationDemographic%5B%5D=seinen", 1, true), "demographic filter")
    check(url:find("includedTags%5B%5D=391b0423", 1, true) and not url:find("bad", 1, true), "tag filter sanitised")
    dex:search(http, "Frieren", 1)
    check(url:find("title=Frieren", 1, true) and url:find("order%5Brelevance%5D=desc", 1, true), "query uses relevance")
    function http:json_opts(u)
        url = u
        return { result = "ok", data = { id = id, attributes = {
            title = { en = "Title" }, description = { en = "Desc", fr = "Desc FR" }, status = "hiatus",
            publicationDemographic = "shounen",
            tags = { { attributes = { name = { en = "Action" } } } } },
            relationships = { { type = "author", attributes = { name = "Au" } },
                { type = "artist", attributes = { name = "Ar" } },
                { type = "cover_art", attributes = { fileName = "c.png" } } } } }
    end
    local d = dex:details(http, { id = id })
    eq(d.title, "Title"); eq(d.author, "Au"); eq(d.artist, "Ar"); eq(d.description, "Desc")
    eq(d.status, "hiatus"); eq(d.genres[1], "Shounen"); eq(d.genres[2], "Action")
    eq(d.cover_url, "https://uploads.mangadex.org/covers/" .. id .. "/c.png.512.jpg")
    eq(all_sources.mangadex_fr:details(http, { id = id }).description, "Desc FR", "localized description")
    function http:json_opts(u)
        url = u
        return { result = "ok", total = 1, data = { { id = id, attributes = { chapter = "7", pages = 3,
            publishAt = "2024-01-02T03:04:05+00:00" }, relationships = {
            { type = "scanlation_group", attributes = { name = "G1" } },
            { type = "scanlation_group", attributes = { name = "G2" } } } } } }
    end
    local ch = dex:chapters(http, { id = id })
    eq(ch[1].date_upload, 1704164645, "chapter date"); eq(ch[1].scanlator, "G1 & G2", "scanlators")
    eq(ch[1].title, "Chapter 7", "clean label, group only in scanlator")
    function http:json_opts()
        return { result = "ok", baseUrl = "https://h.test", chapter = { hash = "h", dataSaver = { "1.jpg" } } }
    end
    local p = dex:pages(http, { id = id })
    check(p[1].headers["User-Agent"], "page UA header")
end)

---------------------------------------------------------------- WeebCentral v2
section("WeebCentral contract v2", function()
    local wc = all_sources.weebcentral
    local seen
    local http = stub({})
    function http:get(u) seen = u; return "<article><section><a href='/series/X1/t'><div>T</div></a></section></article>" end
    eq(#wc:latest(http, 1).items, 1)
    check(seen:find("sort=Latest%20Updates", 1, true), "latest sort")
    wc:search(http, "", 1, { sort = "Alphabet", status = { "Ongoing", "Bogus" }, genre = "Action", adult = "False" })
    check(seen:find("sort=Alphabet", 1, true) and seen:find("included_status=Ongoing", 1, true)
        and not seen:find("Bogus", 1, true) and seen:find("included_tag=Action", 1, true)
        and seen:find("adult=False", 1, true), "filters")
    http = stub({ ["https://weebcentral.com/series/X1"] = [[<main><section x-data="{}"><section>
        <h1 class="md:hidden text-2xl">My &amp; Title</h1><picture><source srcset="https://c.test/cover/normal/X1.webp"></picture>
        <ul><li><strong>Author(s): </strong><span><a href="/search?author=A">Auth</a></span></li>
        <li><strong>Tags(s): </strong><span><a href="#">Action</a>,</span><span><a href="#">Drama</a></span></li>
        <li><strong>Type: </strong><a href="#">Manhwa</a></li>
        <li><strong>Status: </strong><a href="#">Complete</a></li></ul></section>
        <section><ul><li><strong>Description</strong><p class="whitespace-pre-wrap">Line one.
Line two &amp; more.</p></li></ul></section></section></main>]],
        ["https://weebcentral.com/series/X1/full-chapter-list"] = [[<div x-data="{}"><a href="/chapters/C2" class="x">
        <span class="me-2"><img src="/static/images/official.png"></span><span class="grow flex"><span class="">Chapter 2</span>
        <span class="flex link-info"><span class="hidden">Last Read</span></span></span>
        <time datetime="2026-11-27T02:24:19.982Z">x</time></a></div>
        <div x-data="{}"><a href="/chapters/C1"><span class="grow flex"><span class="">Chapter 1</span></span></a></div>]] })
    local d = wc:details(http, { id = "X1" })
    eq(d.title, "My & Title"); eq(d.author, "Auth"); eq(d.status, "completed")
    eq(table.concat(d.genres, ","), "Action,Drama,Manhwa"); eq(d.description, "Line one.\nLine two & more.")
    eq(d.cover_url, "https://c.test/cover/normal/X1.webp")
    local ch = wc:chapters(http, { id = "X1" })
    eq(#ch, 2); eq(ch[1].title, "Chapter 2"); eq(ch[1].number, 2); eq(ch[1].scanlator, "Official")
    eq(ch[1].date_upload, C.utc(2026, 11, 27, 2, 24, 19)); eq(ch[2].date_upload, nil)
end)

---------------------------------------------------------------- recordings
local replayed = 0
local replay_ids = {} -- source id -> { manga = listing item, chapters = list }, for the Mihon checks
local p = io.popen("ls -1 '" .. fixtures .. "' 2>/dev/null")
local dirs = {}
for name in p:lines() do dirs[#dirs + 1] = name end
p:close()
table.sort(dirs)
for _, id in ipairs(dirs) do
    local dir = fixtures .. id .. "/"
    local src = all_sources[id]
    local rec_text = read(dir .. "recording.lua")
    if rec_text then
        section("replay " .. id, function()
            assert(src, "fixtures for unknown source " .. id)
            local rec = dofile(dir .. "recording.lua")
            local routes = {}
            for _, r in ipairs(rec.routes) do
                local body = assert(read(dir .. r.file), "missing fixture " .. r.file)
                routes[r.method .. " " .. r.url .. (r.body and (" " .. r.body) or "")] = body
            end
            local http = stub(routes)
            local s = rec.steps
            local listing = src:popular(http, 1)
            eq(#listing.items, s.popular.count, id .. " popular count")
            eq(listing.items[1].id, s.popular.first_id, id .. " first id")
            eq(listing.items[1].title, s.popular.first_title, id .. " first title")
            for _, it in ipairs(listing.items) do
                check(type(it.id) == "string" and it.id ~= "" and type(it.title) == "string" and it.title ~= "",
                    id .. " item id/title")
                check(it.url == nil or it.url:match("^https://"), id .. " item url")
                check(it.cover_url == nil or it.cover_url:match("^https://"), id .. " cover url " .. tostring(it.cover_url))
            end
            if s.latest then
                local l = src:latest(http, 1)
                eq(#l.items, s.latest.count, id .. " latest count")
                eq(l.items[1] and l.items[1].id, s.latest.first_id, id .. " latest first id")
            end
            local manga
            for _, it in ipairs(listing.items) do if it.id == (s.popular.pick or s.popular.first_id) then manga = it end end
            assert(manga, id .. " picked item missing")
            if s.details then
                local d = src:details(http, manga)
                eq(d.title, s.details.title, id .. " details title")
                eq(d.author, s.details.author, id .. " details author")
                eq(d.status, s.details.status, id .. " details status")
                eq(d.genres and #d.genres or 0, s.details.genres, id .. " details genres")
                eq(d.description and #d.description > 0, s.details.description, id .. " details description")
                check(d.status == nil or ({ ongoing = 1, completed = 1, hiatus = 1, cancelled = 1,
                    publishing_finished = 1, unknown = 1 })[d.status], id .. " status value")
            end
            local chapters = src:chapters(http, manga)
            eq(#chapters, s.chapters.count, id .. " chapter count")
            eq(chapters[1].id, s.chapters.first_id, id .. " first chapter id")
            eq(chapters[1].title, s.chapters.first_title, id .. " first chapter title")
            eq(chapters[1].number, s.chapters.first_number, id .. " first chapter number")
            local seen = {}
            for _, c in ipairs(chapters) do
                check(type(c.id) == "string" and not seen[c.id], id .. " unique chapter ids")
                seen[c.id] = true
                check(c.date_upload == nil or (type(c.date_upload) == "number" and c.date_upload > 0), id .. " date type")
                check(type(c.title) == "string" and c.title ~= "", id .. " chapter title")
                check(not c.scanlator or not c.title:find("[" .. c.scanlator .. "]", 1, true),
                    id .. " scanlator belongs in scanlator, not the title: " .. c.title)
            end
            if s.pages then
                local pages = src:pages(http, chapters[1])
                eq(#pages, s.pages.count, id .. " page count")
                eq(pages[1].url, s.pages.first_url, id .. " first page url")
                for _, pg in ipairs(pages) do check(pg.url:match("^https://"), id .. " https page url") end
            end
            if s.search then
                local r = src:search(http, s.search.query, 1)
                eq(#r.items, s.search.count, id .. " search count")
                eq(r.items[1] and r.items[1].id, s.search.first_id, id .. " search first id")
            end
            replay_ids[id] = { manga = manga, chapters = chapters }
            replayed = replayed + 1
        end)
    end
    if read(dir .. "extra.lua") then
        section("extra " .. id, function()
            assert(src, "fixtures for unknown source " .. id)
            local fn = dofile(dir .. "extra.lua")
            fn(src, { check = check, eq = eq, stub = stub, read = function(name) return assert(read(dir .. name), name) end,
                H = H, C = C, json = json })
        end)
    end
end

---------------------------------------------------------------- Mihon mapping
-- Source ids as published in Keiyoushi's repo index (index.json, extensionList,
-- fetched 2026-11-29). Checks name/lang/versionId/id overrides in S.mihon.
local PUBLISHED_IDS = {
    mangadex = "2499283573021220255", mangadex_fr = "4505830566611664829", mangadex_de = "5098537545549490547",
    mangadex_it = "1952071260038453057", mangadex_pt_br = "2655149515337070132",
    mangadex_es_la = "4938773340256184018", mangadex_es = "6400665728063187402",
    weebcentral = "2131019126180322627", webtoons = "2522335540328470744",
    arenascans = "8861274191478178487", asterscans = "1931493862544259486", asurascans = "6247824327199706550",
    comizy = "7716662751992549719", evascans = "1911019612901009263", flamecomics = "8531542650987673943",
    kingofshojo = "9153097368891994905", lagoonscans = "7925933833035450162", madarascans = "9025563662441338944",
    mangabat = "4215511432986138970", mangafox = "6484561431658238800", mangahere = "2",
    mangakakalot = "2528986671771677900", mangakatana = "3170561626848540385", manganato = "1024627298672457456",
    mangaowl = "2031498907928923621", mangapill = "8448310129093543312", mangaread = "2681651342533848540",
    mangasushi = "3606721916149050760", mangatown = "2703831045012166262", manhuahot = "7638481723868333116",
    manhuaplus = "9030178752551947945", manhwatop = "5177484976652938680", rackus = "263040414613624318",
    thunderscans = "2848420679472350044", toonily = "5190569675461947007", violetscans = "9079184529211162476",
}

-- Exact Keiyoushi url formats: { mihon url, our id, ctx } for manga ("m") and
-- chapters ("c"). `back = false` marks a legacy/alternate spelling that maps
-- to our id but is not what we write.
local MD = "a1c7c817-4e59-43b7-9365-09675a149a6f"
local MIHON_EXAMPLES = {
    mangadex = { m = { { "/manga/" .. MD, MD } }, c = { { "/chapter/" .. MD, MD } } },
    mangadex_pt_br = { m = { { "/manga/" .. MD, MD } }, c = { { "/chapter/" .. MD, MD } } },
    weebcentral = {
        m = { { "/series/01J76XYCERXE60T7FKXVCCAQ0H", "01J76XYCERXE60T7FKXVCCAQ0H" },
            { "/series/01J76XYCERXE60T7FKXVCCAQ0H/Omniscient-Reader", "01J76XYCERXE60T7FKXVCCAQ0H", back = false } },
        c = { { "/chapters/01J76XZ0AT4M8KD7GWJ6R5ZK7B", "01J76XZ0AT4M8KD7GWJ6R5ZK7B" } } },
    arenascans = {
        m = { { "/manga/how-to-get-my-husband-on-my-side/", "how-to-get-my-husband-on-my-side" },
            { "/series/how-to-get-my-husband-on-my-side", "how-to-get-my-husband-on-my-side", back = false } },
        c = { { "/how-to-get-my-husband-on-my-side-137/", "how-to-get-my-husband-on-my-side-137" },
            { "#locked-123", nil }, { "/?p=123", nil } } },
    evascans = { m = { { "/series/abc/", "abc" } } },
    thunderscans = { m = { { "/comics/demonic-emperor/", "demonic-emperor" } },
        c = { { "/demonic-emperor-chapter-942/", "demonic-emperor-chapter-942" } } },
    violetscans = { m = { { "/comics/x/", "x" } } },
    mangaread = {
        m = { { "/manga/martial-peak/", "/manga/martial-peak/" },
            { "/manga/martial-peak", "/manga/martial-peak/", back = false },
            { "48213", "/manga/martial-peak/", { memo = '{"path":"/manga/martial-peak/","genres":[]}' }, back = false },
            { "48213", nil } },
        c = { { "chapter-3862", "/manga/martial-peak/chapter-3862/", { manga_id = "/manga/martial-peak/" } },
            { "chapter-3862", "/manga/martial-peak/chapter-3862/", { memo = { mangaPath = "/manga/martial-peak/" } }, back = false },
            { "/manga/martial-peak/chapter-3862/", "/manga/martial-peak/chapter-3862/", back = false },
            { "chapter-3862", nil } } },
    toonily = { m = { { "/serie/tbate/", "/serie/tbate/" }, { "/webtoon/tbate/", "/serie/tbate/", back = false } } },
    mangaowl = { m = { { "/read-1/dark-fall/", "/read-1/dark-fall/" } } },
    mangakakalot = {
        m = { { "/manga/martial-peak", "martial-peak" },
            { "https://www.mangakakalove.com/manga/old-slug", "martial-peak", { memo = '{"slug":"martial-peak"}' }, back = false },
            { "https://mangakakalot.com/manga/ab123456", "my-title-1", { title = "My Title! 1" }, back = false } },
        c = { { "https://www.katamanga.com/manga/martial-peak/chapter-3862", "martial-peak/chapter-3862" },
            { "https://www.mangakakalove.com/manga/martial-peak/chapter-3862", "martial-peak/chapter-3862", back = false } } },
    manganato = { c = { { "https://www.saiyanmanga.com/manga/martial-peak/chapter-3862", "martial-peak/chapter-3862" } } },
    mangabat = { c = { { "https://www.mangabats.com/manga/martial-peak/chapter-3862", "martial-peak/chapter-3862" } } },
    mangahere = { m = { { "/manga/black_clover/", "black_clover" } },
        c = { { "/manga/black_clover/c392/1.html", "black_clover/c392/1.html" } } },
    mangafox = { c = { { "/manga/a_b/v01/c131/1.html", "a_b/v01/c131/1.html" } } },
    mangapill = { m = { { "/manga/1/berserk", "1/berserk" } },
        c = { { "/chapters/1-20386000/berserk-chapter-386", "1-20386000/berserk-chapter-386" } } },
    mangakatana = { m = { { "/manga/the-return-of-the-crazy-demon.25882", "the-return-of-the-crazy-demon.25882" } },
        c = { { "/manga/the-return-of-the-crazy-demon.25882/c222", "the-return-of-the-crazy-demon.25882/c222" } } },
    mangatown = { m = { { "/manga/onepunch_man/", "onepunch_man" } },
        c = { { "/manga/onepunch_man/c180/", "onepunch_man/c180" }, { "/manga/onepunch_man/v05/c031/", "onepunch_man/v05/c031" } } },
    asurascans = { m = { { "/series/overgeared", "overgeared" } },
        c = { { "/series/overgeared/chapter/350", "overgeared/350" }, { "/series/overgeared/chapter/12.5", "overgeared/12.5" } } },
    flamecomics = { m = { { "/series/2", "2" } }, c = { { "/series/2/eaaea8cb6daa78f5", "2/eaaea8cb6daa78f5" } } },
    comizy = { m = { { "/flashlight", "flashlight" }, { "/flashlight#12345", "flashlight", back = false } },
        c = { { "/flashlight/chapter-74", "flashlight/chapter-74" } } },
    webtoons = {
        m = { { "/en/romance/accidental-assassin/list?title_no=8167", "/en/romance/accidental-assassin/list?title_no=8167" },
            { "/episodeList?titleNo=8167", nil } },
        c = { { "/en/romance/accidental-assassin/s2-episode-68/viewer?title_no=8167&episode_no=68",
            "/en/romance/accidental-assassin/s2-episode-68/viewer?title_no=8167&episode_no=68" } } },
}

section("Mihon source mapping (S.mihon)", function()
    local Backup = dofile(plugin .. "backup.lua")
    local index = {}
    for _, e in ipairs(dofile(plugin .. "catalog/index.lua")) do index[e.id] = e end
    local ids = {}
    for id, src in pairs(all_sources) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local m = all_sources[id].mihon
        check(type(m) == "table", id .. " has S.mihon")
        check(type(m.name) == "string" and m.name ~= "" and type(m.lang) == "string" and m.lang ~= "", id .. " mihon name/lang")
        check(type(m.version_id) == "number", id .. " mihon version_id")
        check(m.id == nil or (type(m.id) == "string" and m.id:match("^%d+$")), id .. " mihon id is a decimal string")
        for _, fn in ipairs({ "manga_id", "manga_url", "chapter_id", "chapter_url" }) do
            check(type(m[fn]) == "function", id .. " mihon." .. fn)
        end
        local generated = Backup.sourceId(m.name, m.lang, m.version_id)
        check(type(generated) == "string" and generated:match("^%d+$"), id .. " Backup.sourceId gives a decimal string")
        eq(m.id or generated, PUBLISHED_IDS[id], id .. " Mihon source id")
        if index[id] then eq(index[id].mihon_id, m.id or generated, id .. " index.lua mihon_id") end
        -- The id functions never raise on junk.
        for _, junk in ipairs({ "", "/", "x", "https://example.com", "/../../etc/passwd" }) do
            check(m.manga_id(junk) == nil or type(m.manga_id(junk)) == "string", id .. " manga_id(junk)")
            check(m.chapter_id(junk) == nil or type(m.chapter_id(junk)) == "string", id .. " chapter_id(junk)")
        end
        check(m.manga_id(nil) == nil and m.chapter_id(42) == nil, id .. " non-string urls")

        -- Recorded ids round-trip.
        local r = replay_ids[id]
        if r then
            local mid = r.manga.id
            local url = m.manga_url(mid, r.manga)
            check(type(url) == "string", id .. " manga_url is a string")
            eq(m.manga_id(url), mid, id .. " manga_id(manga_url(id))")
            for i, c in ipairs(r.chapters) do
                local cu = m.chapter_url(c.id, c, { manga_id = mid })
                check(type(cu) == "string", id .. " chapter_url is a string")
                eq(m.chapter_id(cu, { manga_id = mid }), c.id, id .. " chapter_id(chapter_url(id)) #" .. i)
                if m.chapter_memo then
                    local memo = m.chapter_memo(c.id, c, { manga_id = mid })
                    eq(m.chapter_id(cu, { memo = memo }), c.id, id .. " chapter memo round trip #" .. i)
                end
            end
            if m.manga_memo then
                local memo = m.manga_memo(mid, r.manga)
                check(type(memo) == "string" and json.decode(memo), id .. " manga_memo is JSON")
            end
            -- A url read from a Mihon backup is written back unchanged.
            eq(m.manga_url(mid, { mihon_url = url }), url, id .. " keeps mihon_url")
            eq(m.manga_url(mid, { mihon_url = "/somewhere/else-entirely/x/y" }), url, id .. " ignores foreign mihon_url")
        end

        -- Keiyoushi url formats.
        local ex = MIHON_EXAMPLES[id]
        for _, kind in ipairs({ "m", "c" }) do
            for _, e in ipairs(ex and ex[kind] or {}) do
                local url, want, ctx = e[1], e[2], e[3]
                local got = kind == "m" and m.manga_id(url, ctx) or m.chapter_id(url, ctx)
                eq(got, want, id .. " " .. kind .. " " .. url)
                if want and e.back ~= false then
                    local back = kind == "m" and m.manga_url(want, {}, ctx) or m.chapter_url(want, {}, ctx)
                    eq(back, url, id .. " writes " .. url)
                end
            end
        end
    end
    for id in pairs(PUBLISHED_IDS) do check(all_sources[id], "published id for unknown source " .. id) end
    -- Madara memos are what lib-multisrc/madara reads.
    local mr = all_sources.mangaread.mihon
    eq(json.decode(mr.manga_memo("/manga/x/")).path, "/manga/x/")
    eq(json.decode(mr.chapter_memo("/manga/x/chapter-1/")).mangaPath, "/manga/x/")
    eq(json.decode(all_sources.mangabat.mihon.manga_memo("x")).slug, "x")
    eq(json.decode(all_sources.asurascans.mihon.manga_memo("overgeared",
        { url = "https://asurascans.com/comics/overgeared-1a2b3c4d" })).slug, "overgeared-1a2b3c4d")
    -- Madara chapter urls keep Mihon's old full-path spelling when we have it.
    eq(mr.chapter_url("/manga/x/chapter-1/", { mihon_url = "/manga/x/chapter-1/" }), "/manga/x/chapter-1/")
    eq(mr.chapter_url("/manga/x/chapter-1/", { mihon_url = "chapter-1" }), "chapter-1")
end)

section("every catalog source has offline fixtures", function()
    for _, file in ipairs(catalog_files) do
        local src = dofile(plugin .. "catalog/" .. file)
        local dir = fixtures .. src.id .. "/"
        local covered = read(dir .. "recording.lua") or read(dir .. "extra.lua")
        if src.id:match("^mangadex_") then covered = true end -- shared base, tested above
        check(covered, src.id .. " needs fixtures/" .. src.id .. "/recording.lua or extra.lua")
    end
end)

print(string.format("Catalog checks: %d passed, %d recordings replayed, %d failing sections", count, replayed, #failures))
if #failures > 0 then
    print("FAILED: " .. table.concat(failures, ", "))
    os.exit(1)
end
