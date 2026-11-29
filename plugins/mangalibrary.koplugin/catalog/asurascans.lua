-- Asura Scans (English). Native Lua adaptation of Keiyoushi's AsuraScans
-- extension (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- Uses the public JSON API at api.asurascans.com (the HTML site is behind a
-- Cloudflare challenge). Premium/locked chapters are hidden; chapters whose
-- images are tile-scrambled cannot be descrambled here and raise an error.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")
local json = require("dkjson")

local BASE = "https://asurascans.com"
local API = "https://api.asurascans.com/api"
local LIMIT = 20

local S = {
    id = "asurascans", name = "Asura Scans", lang = "en", version = 1, nsfw = false,
    base_url = BASE, supports_latest = true,
    icon_url = BASE .. "/apple-touch-icon.png",
    description = "Popular scanlation group for Korean manhwa (Solo Max-Level Newbie, Overgeared...). "
        .. "Premium early-access chapters are hidden.",
}

local SORTS = { { "Popular", "popular" }, { "Latest update", "latest" }, { "Rating", "rating" },
    { "A-Z", "title" }, { "Newest", "update" } }
local STATUSES = { { "All", "" }, { "Ongoing", "ongoing" }, { "Completed", "completed" },
    { "Hiatus", "hiatus" }, { "Dropped", "dropped" } }
local TYPES = { { "All", "" }, { "Manhwa", "manhwa" }, { "Manhua", "manhua" }, { "Manga", "manga" } }
local GENRES = {}
for _, g in ipairs({ "Action", "Adventure", "Comedy", "Drama", "Fantasy", "Isekai", "Magic", "Martial Arts",
    "Murim", "Mystery", "Reincarnation", "Romance", "School Life", "Sci-fi", "Shounen", "Slice of Life",
    "Supernatural", "System", "Thriller", "Tragedy" }) do
    GENRES[#GENRES + 1] = { g, (g:lower():gsub("[^%w]+", "-")) }
end
S.filters = {
    { key = "sort", name = "Sort", type = "select", default = 1, options = SORTS },
    { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
    { key = "type", name = "Type", type = "select", default = 1, options = TYPES },
    { key = "genre", name = "Genres", type = "multi", options = GENRES },
}
local function pick(list, v)
    for _, o in ipairs(list) do if o[2] == v and v ~= "" then return v end end
    return nil
end

local function get_json(http, url)
    local body = H.check(http:get(url, { ["Accept"] = "application/json" }), "Asura Scans")
    local data = json.decode(body)
    assert(type(data) == "table", "Asura Scans API returned invalid JSON")
    return data
end

local function str(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

local function valid_slug(s)
    return type(s) == "string" and s:match("^[%w%-]+$") and s or nil
end

local function list(http, page, params)
    local url = API .. "/series?offset=" .. ((C.page(page) - 1) * LIMIT) .. "&limit=" .. LIMIT .. params
    local data = get_json(http, url)
    local items = {}
    for _, s in ipairs(type(data.data) == "table" and data.data or {}) do
        local slug = valid_slug(s.slug)
        if slug and str(s.title) then
            items[#items + 1] = { id = slug, title = H.decode(s.title), url = BASE .. (str(s.public_url) or ("/series/" .. slug)),
                cover_url = str(s.cover) and H.absolute(BASE .. "/", s.cover) or nil }
        end
    end
    local meta = type(data.meta) == "table" and data.meta or {}
    return { items = items, has_next = meta.has_more == true }
end

function S:popular(http, page) return list(http, page, "&sort=popular") end
function S:latest(http, page) return list(http, page, "&sort=latest") end

function S:search(http, query, page, filters)
    query = query or ""
    filters = filters or {}
    local params = ""
    if query ~= "" then params = params .. "&search=" .. H.encode(query) end
    local sort = pick(SORTS, filters.sort)
    if sort then params = params .. "&sort=" .. sort elseif query == "" then params = params .. "&sort=popular" end
    local status = pick(STATUSES, filters.status)
    if status then params = params .. "&status=" .. status end
    local kind = pick(TYPES, filters.type)
    if kind then params = params .. "&type=" .. kind end
    local genres = filters.genre
    if type(genres) == "string" then genres = { genres } end
    local chosen = {}
    for _, g in ipairs(type(genres) == "table" and genres or {}) do
        if pick(GENRES, g) then chosen[#chosen + 1] = g end
    end
    if #chosen > 0 then params = params .. "&genres=" .. H.encode(table.concat(chosen, ",")) end
    return list(http, page, params)
end

local function check_slug(manga)
    local slug = valid_slug(manga.id)
        or (manga.url and (manga.url:match("/series/([%w%-]+)") or manga.url:match("/comics/([%w%-]-)%-%x%x%x%x%x%x%x%x$")))
    assert(valid_slug(slug), "Invalid Asura Scans series id")
    return slug
end

local STATUS = { ongoing = "ongoing", completed = "completed", hiatus = "hiatus", dropped = "cancelled",
    axed = "cancelled", season_end = "hiatus" }

function S:details(http, manga)
    local slug = check_slug(manga)
    local data = get_json(http, API .. "/series/" .. slug)
    local s = type(data.series) == "table" and data.series or data.data
    assert(type(s) == "table" and str(s.title), "Asura Scans series not found")
    local genres = {}
    if str(s.type) then genres[1] = s.type:sub(1, 1):upper() .. s.type:sub(2) end
    for _, g in ipairs(type(s.genres) == "table" and s.genres or {}) do
        if type(g) == "table" and str(g.name) then C.add_unique(genres, g.name) end
    end
    return {
        title = H.decode(s.title),
        author = str(s.author) and H.clean(s.author) or nil,
        artist = str(s.artist) and H.clean(s.artist) or nil,
        description = str(s.description) and H.clean(s.description, true) or nil,
        genres = genres,
        status = STATUS[s.status] or "unknown",
        cover_url = str(s.cover) and H.absolute(BASE .. "/", s.cover) or manga.cover_url,
        url = BASE .. (str(s.public_url) or ("/series/" .. slug)),
    }
end

local function number_text(n)
    if n == math.floor(n) then return string.format("%d", n) end
    return (string.format("%.2f", n):gsub("0+$", ""):gsub("%.$", ""))
end

function S:chapters(http, manga)
    local slug = check_slug(manga)
    local data = get_json(http, API .. "/series/" .. slug .. "/chapters")
    local chapters, seen = {}, {}
    for _, c in ipairs(type(data.data) == "table" and data.data or {}) do
        local n = tonumber(c.number)
        if n and not c.is_premium and not c.is_locked then
            local num = number_text(n)
            local id = slug .. "/" .. num
            if not seen[id] then
                seen[id] = true
                local title = "Chapter " .. num
                local name = str(c.title) and H.clean(c.title)
                if name and name ~= "" and name:lower() ~= title:lower() then title = title .. ": " .. name end
                chapters[#chapters + 1] = { id = id, title = title, url = BASE .. "/comics/" .. slug .. "/chapter/" .. num,
                    number = n, date_upload = C.date(str(c.published_at) or str(c.created_at)) }
            end
        end
    end
    return chapters
end

function S:pages(http, chapter)
    local id = chapter.id
    local slug, num = (id or ""):match("^([%w%-]+)/(%d+%.?%d*)$")
    assert(slug, "Invalid Asura Scans chapter id")
    local data = get_json(http, API .. "/series/" .. slug .. "/chapters/" .. num)
    local d = type(data.data) == "table" and data.data or {}
    local c = type(d.chapter) == "table" and d.chapter or {}
    if d.is_locked == true or (str(d.access_gate) and d.access_gate ~= "") then
        error("This Asura Scans chapter is locked (premium or early access).", 0)
    end
    local pages = {}
    for _, p in ipairs(type(c.pages) == "table" and c.pages or {}) do
        if type(p) == "table" and str(p.url) then
            if type(p.tiles) == "table" and #p.tiles > 0 then
                error("Asura Scans serves this chapter as scrambled tiles, which cannot be reassembled on the e-reader.", 0)
            end
            local url = H.absolute(BASE .. "/", p.url)
            if url then pages[#pages + 1] = { url = url, headers = { ["Referer"] = BASE .. "/" } } end
        end
    end
    if #pages == 0 then error("Asura Scans returned no images for this chapter.", 0) end
    return pages
end

-- Mihon (src/en/asurascans): SManga.url = "/series/<api slug>" with memo
-- {"slug": <public slug, may carry a random "-xxxxxxxx" suffix>};
-- SChapter.url = "/series/<api slug>/chapter/<number>" with memo
-- {"mangaSlug": ...}. Mihon asks to refresh the chapter list when a chapter
-- memo is missing, so chapter_memo is not provided.
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.new({
    name = "Asura Scans", lang = "en",
    manga_id = function(url) return Mi.bare(url):match("^/series/([%w%-_.]+)/?$") end,
    manga_url = function(id) return "/series/" .. id end,
    manga_memo = function(id, manga)
        local public = Mi.bare(manga and manga.url or "")
        return Mi.json({ slug = public and public:match("^/comics/([%w%-_.]+)") or id })
    end,
    chapter_id = function(url)
        local slug, num = Mi.bare(url):match("^/series/([%w%-_.]+)/chapter/([%d.]+)/?$")
        return slug and (slug .. "/" .. num) or nil
    end,
    chapter_url = function(id)
        local slug, num = id:match("^(.+)/([^/]+)$")
        return "/series/" .. slug .. "/chapter/" .. num
    end,
})

return S
