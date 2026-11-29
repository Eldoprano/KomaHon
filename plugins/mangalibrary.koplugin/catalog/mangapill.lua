-- MangaPill (English). Native Lua adaptation of Keiyoushi's MangaPill
-- extension (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- Images and covers need the site Referer.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")

local BASE = "https://mangapill.com"
local REFERER = { ["Referer"] = BASE .. "/" }
local S = {
    id = "mangapill", name = "MangaPill", lang = "en", version = 1, nsfw = false,
    base_url = BASE, supports_latest = true,
    icon_url = BASE .. "/static/favicon/apple-touch-icon.png",
    description = "Fast manga reader with a large catalogue of Japanese manga (manhwa were removed by the site).",
}

local GENRES = { "Action", "Adventure", "Cars", "Comedy", "Dementia", "Demons", "Drama", "Ecchi", "Fantasy",
    "Game", "Harem", "Historical", "Horror", "Josei", "Kids", "Magic", "Martial Arts", "Mecha", "Military",
    "Music", "Mystery", "Parody", "Police", "Psychological", "Romance", "Samurai", "School", "Sci-Fi",
    "Seinen", "Shoujo", "Shoujo Ai", "Shounen", "Shounen Ai", "Slice of Life", "Space", "Sports",
    "Super Power", "Supernatural", "Thriller", "Vampire", "Yaoi", "Yuri" }
local genre_options, valid_genre = {}, {}
for _, g in ipairs(GENRES) do genre_options[#genre_options + 1] = { g, g }; valid_genre[g] = true end
local TYPES = { { "All", "" }, { "Manga", "manga" }, { "Novel", "novel" }, { "One-Shot", "one-shot" },
    { "Doujinshi", "doujinshi" }, { "Manhwa", "manhwa" }, { "Manhua", "manhua" }, { "OEL", "oel" } }
local STATUSES = { { "All", "" }, { "Publishing", "publishing" }, { "Finished", "finished" },
    { "On hiatus", "on hiatus" }, { "Discontinued", "discontinued" }, { "Not yet published", "not yet published" } }
S.filters = {
    { key = "type", name = "Type", type = "select", default = 1, options = TYPES },
    { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
    { key = "genre", name = "Genres", type = "multi", options = genre_options },
}
local function valid(options, v)
    for _, o in ipairs(options) do if o[2] == v then return v end end
    return ""
end

local function manga_id(href)
    return href and href:match("/manga/(%d+/[^/?#\"]+)")
end

-- Cards: <div> (no class) children of .grid with a /manga/ link.
local function cards(root)
    local items, seen = {}, {}
    for _, grid in ipairs(root:select(".grid")) do
        for _, card in ipairs(grid.nodes or {}) do
            if card.name == "div" and not card.attributes.class then
                local link
                for _, a in ipairs(card:select("a")) do
                    if manga_id(a.attributes.href) then link = a end
                end
                local id = link and manga_id(link.attributes.href)
                local title_node = link and (H.first(link, "div.line-clamp-2") or H.first(card, "div.line-clamp-2"))
                local title = title_node and H.text(title_node) or ""
                if id and title ~= "" and not seen[id] then
                    seen[id] = true
                    local img = H.first(card, "img")
                    items[#items + 1] = { id = id, title = title, url = BASE .. "/manga/" .. id,
                        cover_url = H.absolute(BASE .. "/", H.img(img)), cover_headers = REFERER }
                end
            end
        end
    end
    return items
end

local function document(http, url)
    return H.check(http:get(url, REFERER), "MangaPill")
end

function S:popular(http, page)
    -- The site only exposes a "Trending" shelf on the home page.
    local body = document(http, BASE .. "/")
    local root = H.parse(body, { from = "Trending Mangas" })
    return { items = cards(root), has_next = false }
end

function S:latest(http, page)
    local root = H.parse(document(http, BASE .. "/chapters"))
    return { items = cards(root), has_next = false }
end

function S:search(http, query, page, filters)
    query = query or ""
    filters = filters or {}
    if query == "" and not next(filters) then return self:popular(http, page) end
    local url = BASE .. "/search?q=" .. H.encode_form(query) .. "&page=" .. C.page(page)
    if query == "" then
        url = url .. "&type=" .. H.encode_form(valid(TYPES, filters.type))
            .. "&status=" .. H.encode_form(valid(STATUSES, filters.status))
        local genres = filters.genre
        if type(genres) == "string" then genres = { genres } end
        for _, g in ipairs(type(genres) == "table" and genres or {}) do
            if valid_genre[g] then url = url .. "&genre=" .. H.encode_form(g) end
        end
    end
    local body = document(http, url)
    local root = H.parse(body)
    local has_next = false
    for _, a in ipairs(root:select("a.btn-sm")) do
        if H.has_class(a, "btn") and (a.attributes.href or ""):find("page=", 1, true) then has_next = true end
    end
    return { items = cards(root), has_next = has_next }
end

local function check_id(manga)
    local id = manga.id or manga_id(manga.url)
    assert(type(id) == "string" and id:match("^%d+/[%w%-_.]+$"), "Invalid MangaPill manga id")
    return id
end

local detail_cache = {}
local function detail_page(http, manga)
    local id = check_id(manga)
    local cached = detail_cache[id]
    if cached and os.time() - cached.time < 60 then return cached.body end
    local body = H.prepare(document(http, BASE .. "/manga/" .. id))
    detail_cache = { [id] = { body = body, time = os.time() } }
    return body
end

function S:details(http, manga)
    local body = detail_page(http, manga)
    local title = body:match("<h1[^>]*>(.-)</h1>")
    local info = H.slice(body, "<h1", 'id="chapters"')
    local desc = info:match('<p class="text%-sm text%-%-secondary">(.-)</p>')
    local function labeled(label)
        return info:match("<label[^>]*>" .. label .. "</label>%s*<div>(.-)</div>")
    end
    local genres = {}
    for g in info:gmatch('<a[^>]-href="/search%?genre=[^"]*"[^>]*>(.-)</a>') do C.add_unique(genres, H.clean(g)) end
    local type_ = labeled("Type")
    if type_ then C.add_unique(genres, H.clean(type_)) end
    local cover = info:match('<img[^>]-data%-src="([^"]+)"')
    return {
        title = title and H.clean(title) or manga.title,
        description = desc and H.clean(desc, true) or nil,
        genres = genres,
        status = C.status(labeled("Status")),
        cover_url = cover and H.absolute(BASE .. "/", cover) or manga.cover_url,
        url = BASE .. "/manga/" .. check_id(manga),
    }
end

function S:chapters(http, manga)
    local body = detail_page(http, manga)
    local list = H.slice(body, 'id="chapters"')
    local chapters, seen = {}, {}
    for attrs, inner in list:gmatch("<a([^>]-href=\"/chapters/[^\"]+\"[^>]*)>(.-)</a>") do
        local href = H.attr_of(" " .. attrs, "href")
        local id = href and href:match("^/chapters/([%w%-]+/[%w%-_.]+)$")
        if id and not seen[id] then
            seen[id] = true
            local title = H.clean(inner)
            if title == "" then title = H.attr_of(" " .. attrs, "title") or id end
            -- "Group 2 Chapter 386": the group goes in scanlator, not the title.
            local group, rest = title:match("^(Group %d+)%s+(.+)$")
            if group then title = rest end
            chapters[#chapters + 1] = { id = id, title = title, url = BASE .. "/chapters/" .. id,
                number = C.chapter_number(title), scanlator = group }
        end
    end
    return chapters
end

function S:pages(http, chapter)
    local id = chapter.id or (chapter.url or ""):match("/chapters/(.+)$")
    assert(type(id) == "string" and id:match("^[%w%-]+/[%w%-_.]+$"), "Invalid MangaPill chapter id")
    local body = document(http, BASE .. "/chapters/" .. id)
    local pages = {}
    for attrs in H.tags(body, "img", "js-page") do
        local url = H.absolute(BASE .. "/", H.attr_of(attrs, "data-src") or H.attr_of(attrs, "src"))
        if url then pages[#pages + 1] = { url = url, headers = { ["Referer"] = BASE .. "/" } } end
    end
    if #pages == 0 then error("MangaPill returned no chapter images; the site may have changed.") end
    return pages
end

-- Mihon (src/en/mangapill): setUrlWithoutDomain, SManga.url =
-- "/manga/<n>/<slug>", SChapter.url = "/chapters/<n-m>/<slug>".
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.simple({ name = "MangaPill", lang = "en",
    mpat = "/manga/(%d+/[%w%-_.]+)/?", mprefix = "/manga/",
    cpat = "/chapters/([%w%-]+/[%w%-_.]+)/?", cprefix = "/chapters/" })

return S
