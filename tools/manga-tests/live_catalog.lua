-- Capped live smoke for every catalog source (and the preinstalled ones):
-- popular -> details -> chapters -> pages -> first image bytes (magic check).
--
-- From the KOReader runtime directory:
--   SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv /path/to/tools/manga-tests/live_catalog.lua \
--       /path/to/koreader [--only=id1,id2] [--save-fixtures] [--search]
--
-- Politeness: at most MAX_REQUESTS requests and MAX_SECONDS per source, a
-- pause between requests, one image download. Progress is printed with flush
-- and the JSON report (tools/manga-tests/live_catalog_report.json) is rewritten
-- after every step, merging with earlier runs so partial runs are kept.
-- --save-fixtures stores every response (lightly trimmed) under
-- tools/manga-tests/fixtures/<id>/ plus recording.lua for offline replay; the
-- same trimmed body is what the source parses live, so the replay matches.
require("setupkoenv")
local socket = require("socket")
local json = require("dkjson")
local repo = assert(arg[1], "Pass the repository path")
local plugin = repo .. "/plugins/mangalibrary.koplugin/"
local tests = repo .. "/tools/manga-tests/"
local Client = dofile(plugin .. "http.lua")
local C = dofile(plugin .. "sources/lib/common.lua")

local only, save, do_search = nil, false, false
local MAX_REQUESTS, MAX_SECONDS, PAUSE, TOTAL_SECONDS = 14, 150, 1.0, 45 * 60
for i = 2, #arg do
    local a = arg[i]
    if a:match("^%-%-only=") then
        only = {}
        for id in a:match("=(.*)"):gmatch("[^,]+") do only[id] = true end
    elseif a == "--save-fixtures" then save = true
    elseif a == "--search" then do_search = true
    else error("Unknown argument " .. a) end
end

local report_path = tests .. "live_catalog_report.json"
local report = {}
do
    local f = io.open(report_path, "rb")
    if f then
        local ok, old = pcall(json.decode, f:read("*a"))
        f:close()
        if ok and type(old) == "table" and type(old.sources) == "table" then report = old end
    end
end
report.sources = report.sources or {}

local touched = {}
local function write_report()
    -- Merge with the file on disk so parallel runs (--only) keep each other's rows.
    local f0 = io.open(report_path, "rb")
    if f0 then
        local ok, old = pcall(json.decode, f0:read("*a"))
        f0:close()
        if ok and type(old) == "table" and type(old.sources) == "table" then
            for id, row in pairs(old.sources) do
                if not touched[id] then report.sources[id] = row end
            end
        end
    end
    report.updated_utc = os.date("!%Y-%m-%dT%H:%M:%SZ")
    local f = assert(io.open(report_path .. ".part", "wb"))
    assert(f:write(json.encode(report, { indent = true, keyorder = {
        "status", "stage", "error", "requests", "seconds", "popular", "first_title", "details_title",
        "author", "genres", "status_value", "chapters", "first_chapter", "pages", "image", "image_bytes",
        "search", "broken_reason" } })))
    assert(f:close())
    assert(os.rename(report_path .. ".part", report_path))
end

local function log(fmt, ...)
    print(string.format(fmt, ...))
    io.stdout:flush()
end

-- Light, deterministic trimming used for fixtures (and therefore live too).
local function trim(body)
    if type(body) ~= "string" then return body end
    if body:sub(1, 1) == "{" or body:sub(1, 1) == "[" then return body end
    body = body:gsub("<style[%s>].-</style>", ""):gsub("<svg[%s>].-</svg>", "<svg></svg>")
    body = body:gsub("\r", ""):gsub("\n[ \t]+", "\n"):gsub("\n\n+", "\n")
    return body
end

local entries = {}
for _, file in ipairs({ "sources/mangadex.lua", "sources/weebcentral.lua" }) do
    entries[#entries + 1] = { file = file }
end
local index = dofile(plugin .. "catalog/index.lua")
for _, e in ipairs(index) do entries[#entries + 1] = { file = "catalog/" .. e.file } end

local started_all = socket.gettime()
local img_dir = os.getenv("TMPDIR") or "/tmp"

local function run_source(entry)
    local src = dofile(plugin .. entry.file)
    if only and not only[src.id] then return end
    local img_path = img_dir .. "/manga-live-catalog-" .. src.id .. ".bin"
    local r = { status = "running", stage = "start", requests = 0, file = entry.file }
    report.sources[src.id] = r
    touched[src.id] = true
    local t0 = socket.gettime()
    local real = Client.new()
    local recording = { routes = {}, steps = {} }
    local fixture_dir = tests .. "fixtures/" .. src.id .. "/"
    if save then os.execute("mkdir -p '" .. fixture_dir .. "'") end
    local last = 0
    local function guard(url)
        assert(r.requests < MAX_REQUESTS, "Smoke limit: request cap reached")
        assert(socket.gettime() - t0 < MAX_SECONDS, "Smoke limit: per-source time cap reached")
        assert(socket.gettime() - started_all < TOTAL_SECONDS, "Smoke limit: total time cap reached")
        local wait = math.max(PAUSE, tonumber(src.rate_limit) or 0) - (socket.gettime() - last)
        if wait > 0 then socket.sleep(wait) end
        r.requests = r.requests + 1
        log("  [%s] request %d: %s", src.id, r.requests, url:sub(1, 140))
    end
    local function record(method, url, body, payload)
        last = socket.gettime()
        if save and type(body) == "string" then
            local n = #recording.routes + 1
            local ext = (body:sub(1, 1) == "{" or body:sub(1, 1) == "[") and ".json" or ".html"
            local name = string.format("%02d%s", n, ext)
            local f = assert(io.open(fixture_dir .. name, "wb"))
            f:write(body)
            f:close()
            recording.routes[n] = { method = method, url = url, body = payload, file = name }
        end
        return body
    end
    local http = {}
    function http:get(url, headers)
        guard(url)
        return record("GET", url, trim(real:get(url, headers)))
    end
    function http:json(url)
        guard(url)
        local body = real:_request(url, nil, nil, nil, 8 * 1024 * 1024)
        record("GET", url, body)
        return Client.decode_json(body)
    end
    function http:json_opts(url, headers, opts)
        guard(url)
        opts = opts or {}
        opts.url, opts.headers = url, headers
        local body = real:request(opts)
        record(opts.method or "GET", url, body, opts.body)
        return Client.decode_json(body)
    end
    function http:post_json(url, tbl, headers)
        guard(url)
        local payload = json.encode(tbl)
        local body = real:_request(url, headers, payload, nil, 4 * 1024 * 1024)
        record("POST", url, body, payload)
        return Client.decode_json(body)
    end
    function http:post_form(url, fields, headers, opts)
        guard(url)
        local h = { ["Content-Type"] = "application/x-www-form-urlencoded" }
        for k, v in pairs(headers or {}) do h[k] = v end
        opts = opts or {}
        local payload = Client.form_encode(fields)
        opts.url, opts.headers, opts.body, opts.method = url, h, payload, "POST"
        return record("POST", url, trim(real:request(opts)), payload)
    end
    function http:request(opts)
        guard(opts.url)
        local res = real:request(opts)
        if type(res) == "table" then
            record(opts.method or "GET", opts.url, res.body, opts.body)
            return res
        end
        return record(opts.method or "GET", opts.url, trim(res), opts.body)
    end
    function http:download(url, path, headers, max_bytes)
        guard(url)
        return real:download(url, path, headers, max_bytes)
    end
    local function step(name)
        r.stage = name
        r.seconds = math.floor(socket.gettime() - t0)
        write_report()
        log("[%s] %s (%ds, %d requests)", src.id, name, r.seconds, r.requests)
    end
    local ok, err = pcall(function()
        step("popular")
        local listing = src:popular(http, 1)
        assert(type(listing) == "table" and type(listing.items) == "table", "popular() returned no listing")
        r.popular = #listing.items
        r.has_next = listing.has_next and true or false
        assert(#listing.items > 0, "popular() returned no items")
        local manga = listing.items[1]
        for _, it in ipairs(listing.items) do
            assert(type(it.id) == "string" and it.id ~= "", "Item without string id")
            assert(type(it.title) == "string" and it.title ~= "", "Item without title")
        end
        r.first_title, r.first_id = manga.title, manga.id
        recording.steps.popular = { count = #listing.items, first_id = manga.id, first_title = manga.title,
            cover_url = manga.cover_url }
        if src.supports_latest and src.latest and do_search then
            step("latest")
            local l = src:latest(http, 1)
            r.latest = #l.items
            recording.steps.latest = { count = #l.items, first_id = l.items[1] and l.items[1].id }
        end
        -- A popular title may have no hosted chapters (licensed); try a few.
        local chapters, d
        for attempt = 1, math.min(3, #listing.items) do
            manga = listing.items[attempt]
            if src.details then
                step("details")
                d = src:details(http, manga)
                assert(type(d) == "table" and type(d.title) == "string" and d.title ~= "", "details() without title")
            end
            step("chapters")
            chapters = src:chapters(http, manga)
            assert(type(chapters) == "table", "chapters() returned no list")
            if #chapters > 0 then break end
            log("  [%s] %s has no chapters; trying the next popular item", src.id, manga.title)
        end
        assert(#chapters > 0, "chapters() returned nothing for the first popular items")
        r.first_title, r.first_id = manga.title, manga.id
        recording.steps.popular.pick = manga.id
        if d then
            r.details_title, r.author, r.status_value = d.title, d.author, d.status
            r.genres = d.genres and #d.genres or 0
            r.description = d.description and #d.description or 0
            recording.steps.details = { title = d.title, author = d.author, status = d.status,
                genres = d.genres and #d.genres or 0, description = d.description and #d.description > 0 }
        end
        r.chapters = #chapters
        local chapter = chapters[1]
        for _, c in ipairs(chapters) do
            assert(type(c.id) == "string" and c.id ~= "", "Chapter without string id")
        end
        local dated = 0
        for _, c in ipairs(chapters) do if c.date_upload then dated = dated + 1 end end
        r.first_chapter = chapter.title
        r.dated_chapters = dated
        recording.steps.chapters = { count = #chapters, first_id = chapter.id, first_title = chapter.title,
            first_number = chapter.number, dated = dated }
        step("pages")
        local pages = src:pages(http, chapter)
        assert(type(pages) == "table" and #pages > 0, "pages() returned nothing")
        r.pages = #pages
        recording.steps.pages = { count = #pages, first_url = pages[1].url }
        step("image")
        os.remove(img_path)
        local ctype = http:download(pages[1].url, img_path, pages[1].headers, 16 * 1024 * 1024)
        local f = assert(io.open(img_path, "rb"))
        local bytes = f:read(16) or ""
        local size = f:seek("end")
        f:close()
        os.remove(img_path)
        r.image, r.image_bytes, r.content_type = C.image_kind(bytes), size, ctype
        assert(r.image, "First page is not a JPEG/PNG/GIF/WebP image (content-type " .. tostring(ctype) .. ")")
        if do_search and src.search then
            step("search")
            local word = manga.title:match("(%a%a%a%a+)") or manga.title
            local s = src:search(http, word, 1)
            r.search = #s.items
            recording.steps.search = { query = word, count = #s.items, first_id = s.items[1] and s.items[1].id }
        end
    end)
    r.seconds = math.floor(socket.gettime() - t0)
    if ok then
        r.status, r.stage, r.error = "ok", "done", nil
    else
        r.status, r.error = "failed", tostring(err)
    end
    r.broken_reason = src.broken_reason
    if save then
        recording.id = src.id
        recording.recorded_utc = os.date("!%Y-%m-%dT%H:%M:%SZ")
        recording.live_status = r.status
        local f = assert(io.open(fixture_dir .. "recording.lua", "wb"))
        f:write("-- Generated by live_catalog.lua --save-fixtures; replayed by catalog.lua.\nreturn ")
        local function ser(v, ind)
            ind = ind or ""
            if type(v) == "table" then
                local keys, out = {}, {}
                for k in pairs(v) do keys[#keys + 1] = k end
                table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
                for _, k in ipairs(keys) do
                    local key = type(k) == "number" and "" or (k:match("^[%a_][%w_]*$") and k .. " = " or "[" .. string.format("%q", k) .. "] = ")
                    out[#out + 1] = ind .. "  " .. key .. ser(v[k], ind .. "  ")
                end
                return "{\n" .. table.concat(out, ",\n") .. "\n" .. ind .. "}"
            elseif type(v) == "string" then return string.format("%q", v)
            else return tostring(v) end
        end
        f:write(ser(recording), "\n")
        f:close()
    end
    write_report()
    log("[%s] %s%s", src.id, r.status, r.error and (": " .. r.error) or "")
end

for i, entry in ipairs(entries) do
    if socket.gettime() - started_all > TOTAL_SECONDS then
        log("Total time cap reached; stopping before %s", entry.file)
        break
    end
    log("== [%d/%d] %s (elapsed %ds)", i, #entries, entry.file, math.floor(socket.gettime() - started_all))
    local ok, err = pcall(run_source, entry)
    if not ok then log("Could not load %s: %s", entry.file, tostring(err)) end
end
local okc, total = 0, 0
for _, r in pairs(report.sources) do
    total = total + 1
    if r.status == "ok" then okc = okc + 1 end
end
log("Live catalog: %d/%d sources passed. Report: %s", okc, total, report_path)
