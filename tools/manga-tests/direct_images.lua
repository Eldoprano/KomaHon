-- Pages straight from the source's site, with the server as fallback, and
-- cached server ids checked before use (a rebuilt server database reuses
-- the same small numbers for other manga). No network.
local repo = assert(os.getenv("MANGA_REPO") or arg[1], "Set MANGA_REPO to the checkout path")
local P = repo .. "/plugins/mangalibrary.koplugin/"
local Suwayomi = dofile(P .. "suwayomi.lua")
local Download = dofile(P .. "download.lua")
local json = require("dkjson")
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. message, 2) end
    count = count + 1
end

-- HTTP stub: GraphQL routed on a substring of the query; other GETs on the URL.
local function stub(routes, gets)
    local http = { calls = {} }
    function http:request(opts)
        local req = json.decode(opts.body or "{}") or {}
        local call = { url = opts.url, opts = opts, query = req.query or "", variables = req.variables or {} }
        self.calls[#self.calls + 1] = call
        if not opts.body then
            for pattern, res in pairs(gets or {}) do
                if opts.url:find(pattern, 1, true) then
                    if type(res) == "function" then res = res(call) end
                    if type(res) == "string" then error(res, 0) end
                    return res
                end
            end
            error("Unexpected GET " .. opts.url, 0)
        end
        for _, r in ipairs(routes) do
            if call.query:find(r[1], 1, true) then
                local res = r[2]
                if type(res) == "function" then res = res(call) end
                if type(res) == "string" then error(res, 0) end
                return { code = 200, headers = {}, body = json.encode(res) }
            end
        end
        error("Unexpected GraphQL request: " .. call.query, 0)
    end
    return http
end
local function count_calls(http, needle)
    local n = 0
    for _, c in ipairs(http.calls) do if (c.query .. " " .. c.url):find(needle, 1, true) then n = n + 1 end end
    return n
end
local MODERN = { "__type(name:\"Mutation\")", { data = { __type = { fields = {
    { name = "fetchMangaAndChapters" }, { name = "fetchChapterPages" } } } } } }
local CFG = { url = "https://komahon.example.org" }
local SRC = "6084907896154116083"

-- 1. Cached ids are checked once, and replaced when they name another manga.
do
    local http = stub({ MODERN,
        { "manga(id:$id){url sourceId}", function(call)
            if call.variables.id == 46 then return { data = { manga = { url = "/manga/one-piece", sourceId = SRC } } } end
            return { errors = { { message = "The field at path '/manga' was declared as a non null type, but ... null value." } } }
        end },
        { "mangas(condition:{sourceId:$s,url:$u})", function(call)
            return { data = { mangas = { nodes = { { id = call.variables.u == "/manga/berserk" and 12 or 46 } } } } }
        end },
        { "chapter(id:$id){url manga{sourceId}}", function(call)
            return { data = { chapter = { url = call.variables.id == 9 and "/read/one-piece/1" or "/other", manga = { sourceId = SRC } } } }
        end },
        { "chapters(condition:{url:$u})", function()
            return { data = { chapters = { nodes = { { id = 31, manga = { sourceId = SRC } } } } } }
        end },
    })
    local c = Suwayomi.new(http, CFG)
    local good = { id = "/manga/one-piece", suwayomi_id = "46" }
    check(c:resolveManga(SRC, good, http) == 46, "matching cached id is used")
    check(c:resolveManga(SRC, good, http) == 46 and count_calls(http, "url sourceId}") == 1, "checked once per session")
    local moved = { id = "/manga/berserk", suwayomi_id = "46" }
    check(c:resolveManga(SRC, moved, http) == 12, "id of another manga is replaced by a lookup")
    local gone = { id = "/manga/berserk", suwayomi_id = "999" }
    check(c:resolveManga(SRC, gone, http) == 12, "unknown id is replaced by a lookup")
    check(c:resolveChapter(SRC, { id = "/read/one-piece/1", suwayomi_id = "9" }, http) == 9, "matching chapter id")
    check(c:resolveChapter(SRC, { id = "/read/berserk/2", suwayomi_id = "9" }, http) == 31, "wrong chapter id looked up")
    check(c:resolveManga(SRC, { id = "77", suwayomi_id = "77" }, http) == 77, "old numeric entries are not checked")

    local down = stub({ { "manga(id:$id){url sourceId}", "HTTPS connection or timeout failed; check Wi-Fi" } })
    local d = Suwayomi.new(down, CFG)
    local ok, err = pcall(d.resolveManga, d, SRC, { id = "/manga/x", suwayomi_id = "5" }, down)
    check(not ok and tostring(err):find("HTTPS connection", 1, true), "offline: the id is kept and the error shown")
end

-- 2. The page list gets each page's address on the source's site.
do
    local pages_answer = { code = 200, headers = {}, body = json.encode({ chapter = 9, referer = "https://mangafire.example/",
        pages = { "https://cdn.example/1.jpg", json.null, "http://cdn.example/3.jpg", "https://cdn.example/4.jpg" } }) }
    local http = stub({ MODERN,
        { "fetchChapterPages", { data = { fetchChapterPages = { pages = {
            "/api/v1/manga/46/chapter/1/page/0", "/api/v1/manga/46/chapter/1/page/1",
            "/api/v1/manga/46/chapter/1/page/2", "/api/v1/manga/46/chapter/1/page/3" }, chapter = { id = 9, pageCount = 4 } } } } },
    }, { ["/komahon/v1/chapter/9/pages"] = pages_answer })
    local c = Suwayomi.new(http, CFG)
    local pages = c:pageList(9, http)
    check(#pages == 4 and pages[1].url == "https://komahon.example.org/api/v1/manga/46/chapter/1/page/0", "server addresses stay")
    check(pages[1].direct and pages[1].direct.url == "https://cdn.example/1.jpg"
        and pages[1].direct.headers.Referer == "https://mangafire.example/", "direct address with the site's Referer")
    check(pages[2].direct == nil and pages[3].direct == nil and pages[4].direct ~= nil, "missing or plain-http addresses skipped")
    local req = http.calls[#http.calls].opts
    check(req.attempts == 1 and req.timeout <= 15, "one quick request for the addresses")

    local wrong = stub({ MODERN, { "fetchChapterPages", { data = { fetchChapterPages = { pages = { "/api/v1/manga/1/chapter/1/page/0" } } } } } },
        { ["/komahon/"] = pages_answer })
    check(Suwayomi.new(wrong, CFG):pageList(9, wrong)[1].direct == nil, "page count mismatch: no direct addresses")

    local plain = stub({ MODERN, { "fetchChapterPages", { data = { fetchChapterPages = { pages = { "/api/v1/manga/1/chapter/1/page/0" } } } } } },
        { ["/komahon/"] = { code = 404, headers = {}, body = "Not found" } })
    local pc = Suwayomi.new(plain, CFG)
    pc:pageList(1, plain); pc:pageList(1, plain)
    check(count_calls(plain, "/komahon/") == 1 and pc.no_direct, "a server without the gate is asked once")

    local broken = stub({ MODERN, { "fetchChapterPages", { data = { fetchChapterPages = { pages = { "/api/v1/manga/1/chapter/1/page/0" } } } } } },
        { ["/komahon/"] = "HTTPS connection or timeout failed; check Wi-Fi" })
    check(#Suwayomi.new(broken, CFG):pageList(1, broken) == 1, "page list still works when the addresses fail")
end

-- 3. Downloads try the site first, fall back to the server, and stop trying
--    a site that keeps refusing.
do
    local function hex(v) return (v:gsub("%x%x", function(b) return string.char(tonumber(b, 16)) end)) end
    local png = hex("89504e470d0a1a0a0000000d4948445200000001000000010804000000b51c0c020000000b4944415478da6364f80f00010501012718e3660000000049454e44ae426082")
    local http = { log = {} }
    function http:download(url, path, headers, max_bytes, on_retry, opts)
        self.log[#self.log + 1] = { url = url, headers = headers or {}, opts = opts or {} }
        if url:find("blocked.example", 1, true) then error("HTTP 403 from blocked.example", 0) end
        if url:find("good.example", 1, true) then assert(headers.Referer == "https://site.example/", "Referer sent") end
        local f = assert(io.open(path, "wb")); f:write(png); f:close()
    end
    local server = { Authorization = "Basic eA==" }
    local function page(n, direct)
        return { url = "https://komahon.example.org/api/v1/manga/1/chapter/1/page/" .. n, headers = server,
            direct = direct and { url = direct, headers = { Referer = "https://site.example/" } } or nil }
    end
    local pages = { page(0, "https://good.example/0.png"), page(1, "https://blocked.example/1.png"),
        page(2, "https://blocked.example/2.png"), page(3, "https://blocked.example/3.png"), page(4) }
    local root = os.tmpname(); os.remove(root); assert(lfs.mkdir(root))
    local out = Download.run(http, "src", { id = "m", title = "M" }, { id = "c", title = "C" }, pages, root)
    check(lfs.attributes(out, "mode") == "file", "chapter saved")
    local urls = {}
    for _, l in ipairs(http.log) do urls[#urls + 1] = l.url end
    local got = table.concat(urls, " ")
    check(http.log[1].url == "https://good.example/0.png" and http.log[1].opts.attempts == 1, "page 1 from the site, one try")
    check(got:find("blocked.example/1.png https://komahon.example.org/api/v1/manga/1/chapter/1/page/1", 1, true),
        "refused page falls back to the server")
    check(not got:find("blocked.example/3.png", 1, true), "a site refusing twice is not tried again")
    for _, l in ipairs(http.log) do
        if l.url:find("komahon.example.org", 1, true) then check(l.headers.Authorization == "Basic eA==", "server keeps its login") end
        if l.url:find("good.example", 1, true) or l.url:find("blocked.example", 1, true) then
            check(l.headers.Authorization == nil, "the server login never goes to other sites")
        end
    end
    check(#http.log == 7, "7 requests for 5 pages (2 refused tries)")
end

print(string.format("PASS direct images: %d checks", count))
