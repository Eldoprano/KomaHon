-- Comizy (English; formerly MangaBuddy). Native Lua adaptation of Keiyoushi's
-- MangaK theme (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- Listing/chapters use the JSON API at api.comizy.io; details and page images
-- come from the Next.js data embedded in the title/chapter pages.
-- Images need the site Referer.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")
local json = require("dkjson")

local BASE = "https://comizy.io"
local API = "https://api.comizy.io"
local REFERER = { ["Referer"] = BASE .. "/" }

local S = {
    id = "comizy", name = "Comizy (MangaBuddy)", lang = "en", version = 1, nsfw = true,
    base_url = BASE, supports_latest = true,
    icon_url = BASE .. "/static/sites/comizy/icons/favicon-16x16.png",
    description = "Large manga/manhwa/manhua aggregator (the former MangaBuddy). "
        .. "Its popular list is dominated by adult titles; use the content rating filter.",
}

local function opts(list)
    local out = {}
    for _, p in ipairs(list) do out[#out + 1] = { p[1], p[2] } end
    return out
end
local SORTS = opts({ { "Most followed", "popular" }, { "Best match", "" }, { "Latest updated", "latest" },
    { "Recently added", "newest" }, { "Highest rating", "rating" }, { "Most viewed today", "views_today" },
    { "Most viewed 7 days", "views_7days" }, { "Most viewed 30 days", "views_30days" },
    { "Most viewed", "views" }, { "Most chapters", "chapters" } })
local RATINGS = opts({ { "Any", "" }, { "Safe", "safe" }, { "Suggestive", "suggestive" },
    { "Erotica", "erotica" }, { "Pornographic", "pornographic" } })
local STATUSES = opts({ { "Any", "" }, { "Ongoing", "ongoing" }, { "Completed", "completed" } })
local TYPES = opts({ { "Any", "" }, { "Manga", "manga" }, { "Manhwa", "manhwa" }, { "Manhua", "manhua" } })
local GENRES = {}
for _, g in ipairs({ "Action", "Adventure", "Comedy", "Cooking", "Drama", "Fantasy", "Harem", "Historical",
    "Horror", "Isekai", "Martial Arts", "Mecha", "Medical", "Music", "Mystery", "Psychological", "Romance",
    "School Life", "Sci-fi", "Shoujo", "Shounen", "Seinen", "Josei", "Slice of Life", "Sports",
    "Supernatural", "Thriller", "Tragedy", "Adult", "Ecchi", "Smut", "Boys Love", "Girls Love" }) do
    GENRES[#GENRES + 1] = { g, (g:lower():gsub("[^%w]+", "-")) }
end
S.filters = {
    { key = "sort", name = "Sort", type = "select", default = 1, options = SORTS },
    { key = "rating", name = "Content rating", type = "select", default = 1, options = RATINGS },
    { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
    { key = "type", name = "Type", type = "select", default = 1, options = TYPES },
    { key = "genre", name = "Genres", type = "multi", options = GENRES },
}
local function pick(list, v)
    for _, o in ipairs(list) do if o[2] == v and v ~= "" then return v end end
    return nil
end

local function get_json(http, url)
    local body = H.check(http:get(url, REFERER), "Comizy")
    local data = json.decode(body)
    assert(type(data) == "table" and type(data.data) == "table", "Comizy API returned an error")
    return data.data
end

local function slug_of(url)
    if type(url) ~= "string" then return nil end
    local path = url:match("^https://comizy%.io(/.*)$") or url
    local slug = path:match("^/?([%w%-_.]+)/?$") or path:match("^/?([%w%-_.]+)#")
    return slug
end

local function list(http, params)
    local url = API .. "/titles/search?" .. params .. "&limit=24"
    local data = get_json(http, url)
    local items = {}
    for _, it in ipairs(type(data.items) == "table" and data.items or {}) do
        local slug = slug_of(it.url)
        if slug and type(it.name) == "string" then
            items[#items + 1] = { id = slug, title = H.decode(it.name), url = BASE .. "/" .. slug,
                cover_url = type(it.cover) == "string" and H.absolute(BASE .. "/", it.cover) or nil,
                cover_headers = REFERER }
        end
    end
    local p = type(data.pagination) == "table" and data.pagination or {}
    return { items = items, has_next = p.has_next == true }
end

function S:popular(http, page)
    return list(http, "sort=popular&window=week&page=" .. C.page(page))
end

function S:latest(http, page)
    return list(http, "sort=latest&page=" .. C.page(page))
end

function S:search(http, query, page, filters)
    query = query or ""
    filters = filters or {}
    if query == "" and not next(filters) then return self:popular(http, page) end
    local params = "page=" .. C.page(page)
    local q = query:gsub("[^%w%s]", " "):gsub("%s+", " "):match("^%s*(.-)%s*$"):sub(1, 50)
    if q ~= "" then params = params .. "&q=" .. H.encode(q) end
    local sort = pick(SORTS, filters.sort)
    if sort then params = params .. "&sort=" .. sort end
    local rating = pick(RATINGS, filters.rating)
    if rating then params = params .. "&content_rating=" .. rating end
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
    return list(http, params)
end

-- Next.js page data: <script id="__NEXT_DATA__" type="application/json">{...}</script>
local function next_data(body)
    H.check(body, "Comizy")
    local raw = body:match('<script id="__NEXT_DATA__"[^>]*>(.-)</script>')
    assert(raw, "Comizy page has no Next.js data; the site may have changed")
    local data = json.decode(raw)
    assert(type(data) == "table" and type(data.props) == "table" and type(data.props.pageProps) == "table",
        "Comizy returned invalid page data")
    return data.props.pageProps
end

local function check_slug(manga)
    local slug = slug_of(manga.id) or slug_of(manga.url)
    assert(slug and slug:match("^[%w%-_.]+$"), "Invalid Comizy title id")
    return slug
end

local cache = {}
local function title_data(http, manga)
    local slug = check_slug(manga)
    local hit = cache[slug]
    if hit and os.time() - hit.time < 60 then return hit.data end
    local props = next_data(http:get(BASE .. "/" .. slug, REFERER))
    local m = props.initialManga
    assert(type(m) == "table" and type(m.id) == "string", "Comizy title not found")
    cache = { [slug] = { data = m, time = os.time() } }
    return m
end

local function names(list)
    local out = {}
    for _, e in ipairs(type(list) == "table" and list or {}) do
        if type(e) == "table" and type(e.name) == "string" then C.add_unique(out, e.name) end
    end
    return out
end

function S:details(http, manga)
    local m = title_data(http, manga)
    local genres = {}
    if type(m.type) == "table" and type(m.type.name) == "string" and m.type.name ~= "other" then
        genres[1] = m.type.name:sub(1, 1):upper() .. m.type.name:sub(2)
    end
    for _, list in ipairs({ m.demographics, m.formats, m.genres }) do
        for _, n in ipairs(names(list)) do C.add_unique(genres, n) end
    end
    local authors, artists = names(m.authors), names(m.artists)
    return {
        title = type(m.name) == "string" and H.decode(m.name) or manga.title,
        author = #authors > 0 and table.concat(authors, ", ") or nil,
        artist = #artists > 0 and table.concat(artists, ", ") or nil,
        description = type(m.summary) == "string" and H.trim(m.summary) or nil,
        genres = genres,
        status = C.status(type(m.status) == "string" and m.status or nil),
        cover_url = type(m.cover) == "string" and H.absolute(BASE .. "/", m.cover) or manga.cover_url,
        url = BASE .. "/" .. check_slug(manga),
    }
end

function S:chapters(http, manga)
    local m = title_data(http, manga)
    assert(m.id:match("^[%w_-]+$"), "Invalid Comizy API id")
    -- The chapter list is cached at the edge; the title's cache version busts it.
    local cv = tonumber(m.cv) and string.format("%d", m.cv) or tostring(os.time())
    local data = get_json(http, API .. "/titles/" .. m.id .. "/chapters?cv=" .. cv)
    local chapters, seen = {}, {}
    for _, c in ipairs(type(data.chapters) == "table" and data.chapters or {}) do
        local path = type(c.url) == "string" and c.url:match("^/([%w%-_.]+/[%w%-_.]+)$")
        if path and not seen[path] then
            seen[path] = true
            local title = type(c.name) == "string" and H.clean(c.name) or path
            chapters[#chapters + 1] = { id = path, title = title, url = BASE .. "/" .. path,
                number = C.chapter_number(title), date_upload = C.date(c.updated_at) }
        end
    end
    return chapters
end

function S:pages(http, chapter)
    local path = chapter.id or (chapter.url or ""):match("^https://comizy%.io/(.+)$")
    assert(type(path) == "string" and path:match("^[%w%-_.]+/[%w%-_.]+$"), "Invalid Comizy chapter id")
    local props = next_data(http:get(BASE .. "/" .. path, REFERER))
    local images = type(props.initialChapter) == "table" and props.initialChapter.images
    assert(type(images) == "table" and #images > 0, "Comizy returned no chapter images")
    local pages = {}
    for _, u in ipairs(images) do
        local url = type(u) == "string" and H.absolute(BASE .. "/", u)
        if url then pages[#pages + 1] = { url = url, headers = { ["Referer"] = BASE .. "/" } } end
    end
    return pages
end

-- Mihon (src/en/comizy, lib-multisrc/mangak): SManga.url / SChapter.url are
-- the API's relative urls, "/<slug>" and "/<slug>/<chapter>". Entries migrated
-- from MangaBuddy keep an "#<id>" suffix on the manga url.
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.simple({ name = "Comizy", lang = "en",
    mpat = "/([%w%-_.]+)/?", mprefix = "/",
    cpat = "/([%w%-_.]+/[%w%-_.]+)/?", cprefix = "/" })

return S
