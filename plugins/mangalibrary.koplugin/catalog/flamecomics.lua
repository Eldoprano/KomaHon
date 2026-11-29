-- Flame Comics (English). Native Lua adaptation of Keiyoushi's FlameComics
-- extension (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- The site is a Next.js app: listings use its /_next/data/<buildId>/ JSON
-- routes (the build id is read from the small 404 page and cached), series and
-- chapter pages embed the same data in __NEXT_DATA__.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")
local json = require("dkjson")

local BASE = "https://flamecomics.xyz"
local CDN = "https://cdn.flamecomics.xyz/uploads/images/series/"

local S = {
    id = "flamecomics", name = "Flame Comics", lang = "en", version = 1, nsfw = false,
    base_url = BASE, supports_latest = true,
    icon_url = BASE .. "/favicon.ico",
    description = "Scanlation group translating Korean and Chinese webtoons (Omniscient Reader, "
        .. "The Novel's Extra...). Long-strip images.",
}

local function str(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

local function decode(body, what)
    local data = json.decode(body)
    assert(type(data) == "table", "Flame Comics returned invalid " .. what)
    return data
end

local function next_data(body)
    H.check(body, "Flame Comics")
    local raw = body:match('<script id="__NEXT_DATA__"[^>]*>(.-)</script>')
    assert(raw, "Flame Comics page has no Next.js data; the site may have changed")
    local data = decode(raw, "page data")
    return data
end

local build = { id = nil, time = 0 }
local function build_id(http, fresh)
    if not fresh and build.id and os.time() - build.time < 600 then return build.id end
    -- The 404 page is the smallest page that carries the build id.
    local body
    if http.request then
        body = http:request({ url = BASE .. "/404", ok_codes = { 200, 404 } })
    else
        body = http:get(BASE .. "/")
    end
    local id = next_data(body).buildId
    assert(type(id) == "string" and id:match("^[%w_%-]+$"), "Flame Comics build id not found")
    build = { id = id, time = os.time() }
    return id
end

-- Test hook: forget the cached build id.
function S._forget_build() build = { id = nil, time = 0 } end

local function data_route(http, path)
    local id = build_id(http)
    local ok, body = pcall(http.get, http, BASE .. "/_next/data/" .. id .. "/" .. path)
    if not ok then
        -- A new deployment invalidates the build id (HTTP 404); refresh once.
        if not tostring(body):find("HTTP 404", 1, true) then error(body, 0) end
        id = build_id(http, true)
        body = http:get(BASE .. "/_next/data/" .. id .. "/" .. path)
    end
    local data = decode(body, "JSON")
    assert(type(data.pageProps) == "table", "Flame Comics returned no page data")
    return data.pageProps
end

local function item(s)
    local id = tonumber(s.series_id)
    if not id or not str(s.title) then return nil end
    id = string.format("%d", id)
    local cover = str(s.cover) and s.cover:match("^[%w%-_.]+$")
        and (CDN .. id .. "/" .. s.cover .. (tonumber(s.last_edit) and ("?" .. string.format("%d", s.last_edit)) or "")) or nil
    return { id = id, title = H.decode(s.title), url = BASE .. "/series/" .. id, cover_url = cover }
end

local function items(list)
    local out = {}
    for _, s in ipairs(type(list) == "table" and list or {}) do
        local it = type(s) == "table" and item(s)
        if it then out[#out + 1] = it end
    end
    return out
end

local function browse(http)
    local series = data_route(http, "browse.json").series
    assert(type(series) == "table", "Flame Comics returned no series list")
    return series
end

function S:popular(http, page)
    if C.page(page) > 1 then return { items = {}, has_next = false } end
    local series = browse(http)
    table.sort(series, function(a, b)
        return (tonumber(a.popularityRank) or math.huge) < (tonumber(b.popularityRank) or math.huge)
    end)
    return { items = items(series), has_next = false }
end

function S:latest(http, page)
    if C.page(page) > 1 then return { items = {}, has_next = false } end
    return { items = items(data_route(http, "latest.json").allSeries), has_next = false }
end

local function normalize(s)
    return (tostring(s or ""):lower():gsub("[^%w ]", ""))
end

function S:search(http, query, page, filters)
    query = normalize(query)
    if query == "" then return self:popular(http, page) end
    if C.page(page) > 1 then return { items = {}, has_next = false } end
    local hits = {}
    for _, s in ipairs(browse(http)) do
        local titles = { s.title }
        for _, alt in ipairs(type(s.altTitles) == "table" and s.altTitles or {}) do titles[#titles + 1] = alt end
        for _, t in ipairs(titles) do
            if normalize(t):find(query, 1, true) then hits[#hits + 1] = s; break end
        end
    end
    return { items = items(hits), has_next = false }
end

local function check_id(manga)
    local id = manga.id or (manga.url or ""):match("/series/(%d+)")
    assert(type(id) == "string" and id:match("^%d+$"), "Invalid Flame Comics series id")
    return id
end

local cache = {}
local function series_page(http, manga)
    local id = check_id(manga)
    local hit = cache[id]
    if hit and os.time() - hit.time < 60 then return hit.props end
    local props = next_data(http:get(BASE .. "/series/" .. id)).props
    props = type(props) == "table" and props.pageProps
    assert(type(props) == "table" and type(props.series) == "table", "Flame Comics series not found")
    cache = { [id] = { props = props, time = os.time() } }
    return props
end

local STATUS = { ongoing = "ongoing", completed = "completed", hiatus = "hiatus", dropped = "cancelled" }

local function joined(v)
    if type(v) == "table" then
        local out = {}
        for _, x in ipairs(v) do if str(x) then out[#out + 1] = x end end
        return #out > 0 and table.concat(out, ", ") or nil
    end
    return str(v)
end

function S:details(http, manga)
    local s = series_page(http, manga).series
    local genres = {}
    if str(s.type) then genres[1] = s.type end
    for _, t in ipairs(type(s.tags) == "table" and s.tags or {}) do
        if str(t) then C.add_unique(genres, t) end
    end
    local it = item(s) or {}
    return {
        title = H.decode(s.title or manga.title),
        author = joined(s.author), artist = joined(s.artist),
        description = str(s.description) and H.clean(s.description, true) or nil,
        genres = genres,
        status = STATUS[(str(s.status) or ""):lower()] or "unknown",
        cover_url = it.cover_url or manga.cover_url,
        url = BASE .. "/series/" .. check_id(manga),
    }
end

local function number_text(n)
    if n == math.floor(n) then return string.format("%d", n) end
    return (string.format("%.2f", n):gsub("0+$", ""):gsub("%.$", ""))
end

function S:chapters(http, manga)
    local id = check_id(manga)
    local list = series_page(http, manga).chapters
    local chapters, seen = {}, {}
    for _, c in ipairs(type(list) == "table" and list or {}) do
        local token = str(c.token) and c.token:match("^%x+$")
        local n = tonumber(c.chapter)
        if token and not seen[token] then
            seen[token] = true
            local title = n and ("Chapter " .. number_text(n)) or "Chapter"
            if str(c.title) then title = title .. ": " .. H.clean(c.title) end
            chapters[#chapters + 1] = { id = id .. "/" .. token, title = title, url = BASE .. "/series/" .. id .. "/" .. token,
                number = n, date_upload = tonumber(c.release_date) }
        end
    end
    return chapters
end

function S:pages(http, chapter)
    local sid, token = (chapter.id or ""):match("^(%d+)/(%x+)$")
    assert(sid, "Invalid Flame Comics chapter id")
    local props = next_data(http:get(BASE .. "/series/" .. sid .. "/" .. token)).props
    local c = type(props) == "table" and type(props.pageProps) == "table" and props.pageProps.chapter
    assert(type(c) == "table" and type(c.images) == "table", "Flame Comics returned no chapter images")
    -- images is an object keyed "0", "1", ...: order numerically.
    local keys = {}
    for k in pairs(c.images) do if tonumber(k) then keys[#keys + 1] = tonumber(k) end end
    table.sort(keys)
    local stamp = tonumber(c.release_date) and ("?" .. string.format("%d", c.release_date)) or ""
    local pages = {}
    for _, k in ipairs(keys) do
        local img = c.images[tostring(k)] or c.images[k]
        local name = type(img) == "table" and str(img.name)
        if name and name:match("^[%w%-_.]+$") then
            pages[#pages + 1] = { url = CDN .. sid .. "/" .. token .. "/" .. name .. stamp,
                headers = { ["Referer"] = BASE .. "/" } }
        end
    end
    if #pages == 0 then error("Flame Comics returned no chapter images", 0) end
    return pages
end

-- Mihon (src/en/flamecomics, id overridden in build.gradle.kts):
-- SManga.url = "/series/<id>", SChapter.url = "/series/<id>/<token>".
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.simple({ name = "Flame Comics", lang = "en", id = "8531542650987673943",
    mpat = "/series/(%d+)/?", mprefix = "/series/",
    cpat = "/series/(%d+/[%w]+)/?", cprefix = "/series/" })

return S
