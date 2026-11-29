-- MangaKatana (English). Native Lua adaptation of Keiyoushi's MangaKatana
-- extension (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- Page URLs come from a JavaScript array in the chapter page; the image host
-- labels files application/octet-stream, so check bytes, not Content-Type.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")

local BASE = "https://mangakatana.com"
local function referer() return { ["Referer"] = BASE .. "/" } end
local S = {
    id = "mangakatana", name = "MangaKatana", lang = "en", version = 1, nsfw = false,
    base_url = BASE, supports_latest = true,
    icon_url = BASE .. "/static/img/fav.png",
    description = "Long-running English manga reader with a big directory, author search and genre filters.",
}

local GENRES = {
    { "4 koma", "4-koma" }, { "Action", "action" }, { "Adult", "adult" }, { "Adventure", "adventure" },
    { "Artbook", "artbook" }, { "Award winning", "award-winning" }, { "Comedy", "comedy" },
    { "Cooking", "cooking" }, { "Doujinshi", "doujinshi" }, { "Drama", "drama" }, { "Ecchi", "ecchi" },
    { "Erotica", "erotica" }, { "Fantasy", "fantasy" }, { "Gender Bender", "gender-bender" },
    { "Gore", "gore" }, { "Harem", "harem" }, { "Historical", "historical" }, { "Horror", "horror" },
    { "Isekai", "isekai" }, { "Josei", "josei" }, { "Loli", "loli" }, { "Manhua", "manhua" },
    { "Manhwa", "manhwa" }, { "Martial Arts", "martial-arts" }, { "Mecha", "mecha" },
    { "Medical", "medical" }, { "Music", "music" }, { "Mystery", "mystery" }, { "One shot", "one-shot" },
    { "Overpowered MC", "overpowered-mc" }, { "Psychological", "psychological" },
    { "Reincarnation", "reincarnation" }, { "Romance", "romance" }, { "School Life", "school-life" },
    { "Sci-fi", "sci-fi" }, { "Seinen", "seinen" }, { "Sexual violence", "sexual-violence" },
    { "Shota", "shota" }, { "Shoujo", "shoujo" }, { "Shoujo Ai", "shoujo-ai" }, { "Shounen", "shounen" },
    { "Shounen Ai", "shounen-ai" }, { "Slice of Life", "slice-of-life" }, { "Sports", "sports" },
    { "Super power", "super-power" }, { "Supernatural", "supernatural" }, { "Survival", "survival" },
    { "Time Travel", "time-travel" }, { "Tragedy", "tragedy" }, { "Webtoon", "webtoon" }, { "Yaoi", "yaoi" },
    { "Yuri", "yuri" },
}
local SORTS = { { "Latest update", "latest" }, { "New manga", "new" }, { "A-Z", "az" }, { "Number of chapters", "numc" } }
local STATUSES = { { "All", "" }, { "Cancelled", "0" }, { "Ongoing", "1" }, { "Completed", "2" } }
S.filters = {
    { key = "search_by", name = "Search by (text search)", type = "select", default = 1,
      options = { { "Title", "book_name" }, { "Author", "author" } } },
    { key = "sort", name = "Sort", type = "select", default = 1, options = SORTS },
    { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
    { key = "genre", name = "Genres", type = "multi", options = GENRES },
    { key = "genre_mode", name = "Genre match", type = "select", default = 1,
      options = { { "All selected (and)", "and" }, { "Any selected (or)", "or" } } },
}
local function valid(options, v)
    if type(v) ~= "string" then return nil end
    for _, o in ipairs(options) do if o[2] == v then return v end end
    return nil
end

local function manga_id(href)
    return href and href:match("mangakatana%.com/manga/([%w%-_.]+%.%d+)") or nil
end

local function document(http, url)
    return H.check(http:get(url, referer()), "MangaKatana")
end

-- Cards: <div class="item" ...> blocks (book list and the Hot widget).
local function cards(body)
    local items, seen = {}, {}
    local starts = {}
    for pos in body:gmatch('()<div class="item" data%-genre=') do starts[#starts + 1] = pos end
    for i, s in ipairs(starts) do
        local card = body:sub(s, (starts[i + 1] or #body + 1) - 1)
        local href, title = card:match('<h3 class="title">%s*<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
        local id = manga_id(href)
        if id and not seen[id] then
            seen[id] = true
            local cover = card:match('<img[^>]-lazy%-src="([^"]+)"') or card:match('<img[^>]-src="([^"]+)"')
            items[#items + 1] = { id = id, title = H.clean(title), url = BASE .. "/manga/" .. id,
                cover_url = H.absolute(BASE .. "/", cover), cover_headers = referer() }
        end
    end
    return items
end

local function listing(http, url)
    local body = document(http, url)
    local list = H.slice(body, 'id="book_list"', 'id="col_right"')
    return { items = cards(list), has_next = body:find('class="next page-numbers"', 1, true) ~= nil }
end

function S:popular(http, page)
    -- The site has no popularity order; its home page "Hot Manga" widget is it.
    local body = document(http, BASE .. "/")
    local hot = H.slice(body, 'id="hot_book"', 'id="hot_update"')
    return { items = cards(hot), has_next = false }
end

function S:latest(http, page)
    return listing(http, BASE .. "/page/" .. C.page(page))
end

function S:search(http, query, page, filters)
    page = C.page(page)
    query = H.trim(query or "")
    filters = filters or {}
    if query ~= "" then
        local by = valid({ { "", "book_name" }, { "", "author" } }, filters.search_by) or "book_name"
        local body = document(http, BASE .. "/page/" .. page .. "?search=" .. H.encode_form(query)
            .. "&search_by=" .. by)
        if not body:find('id="book_list"', 1, true) and body:find('<h1 class="heading"', 1, true) then
            -- An exact title match redirects straight to the manga page.
            local id = manga_id(body:match('<link rel="canonical" href="([^"]+)"')
                or body:match('<meta property="og:url" content="([^"]+)"'))
            if not id then return { items = {}, has_next = false } end
            local cover = H.slice(body, '<div class="cover">', "</div>"):match('<img[^>]-src="([^"]+)"')
            return { items = { { id = id, title = H.clean(body:match('<h1 class="heading">(.-)</h1>')),
                url = BASE .. "/manga/" .. id, cover_url = H.absolute(BASE .. "/", cover),
                cover_headers = referer() } }, has_next = false }
        end
        local list = H.slice(body, 'id="book_list"', 'id="col_right"')
        return { items = cards(list), has_next = body:find('class="next page-numbers"', 1, true) ~= nil }
    end
    if not next(filters) then return self:popular(http, page) end
    local url = BASE .. "/manga/page/" .. page .. "?filter=1"
    local genres = filters.genre
    if type(genres) == "string" then genres = { genres } end
    local inc = {}
    for _, g in ipairs(type(genres) == "table" and genres or {}) do
        if valid(GENRES, g) then inc[#inc + 1] = g end
    end
    if #inc > 0 then url = url .. "&include=" .. table.concat(inc, "_") end
    url = url .. "&include_mode=" .. (valid({ { "", "and" }, { "", "or" } }, filters.genre_mode) or "and")
    url = url .. "&order=" .. (valid(SORTS, filters.sort) or "latest")
    local status = valid(STATUSES, filters.status)
    if status and status ~= "" then url = url .. "&status=" .. status end
    return listing(http, url .. "&chapters=1")
end

local function check_id(manga)
    local id = manga.id or manga_id(manga.url)
    assert(type(id) == "string" and id:match("^[%w%-_.]+%.%d+$"), "Invalid MangaKatana manga id")
    return id
end

local cache = {}
local function detail_page(http, manga)
    local id = check_id(manga)
    if cache.id == id and os.time() - cache.time < 60 then return cache.body end
    local body = H.prepare(document(http, BASE .. "/manga/" .. id))
    cache = { id = id, body = body, time = os.time() }
    return body
end

function S:details(http, manga)
    local body = detail_page(http, manga)
    local info = H.slice(body, '<div id="single_book">', '<div class="chapters">')
    local authors = {}
    for a in info:gmatch('<a class="author"[^>]*>(.-)</a>') do C.add_unique(authors, H.clean(a)) end
    local genres = {}
    local g = info:match('<div class="genres">(.-)</div>') or ""
    for name in g:gmatch("<a[^>]*>(.-)</a>") do C.add_unique(genres, H.clean(name)) end
    local desc = info:match('<div class="summary">.-<p>(.-)</p>')
    local alt = info:match('<div class="alt_name">(.-)</div>')
    desc = desc and H.clean(desc:gsub("\r?\n", "<br>"), true) or nil
    if desc and alt and H.clean(alt) ~= "" then desc = desc .. "\n\nAlt name(s): " .. H.clean(alt) end
    local cover = H.slice(info, '<div class="cover">', "</div>"):match('<img[^>]-src="([^"]+)"')
    local title = info:match('<h1 class="heading">(.-)</h1>')
    return {
        title = title and H.clean(title) or manga.title,
        author = #authors > 0 and table.concat(authors, ", ") or nil,
        description = desc,
        genres = genres,
        status = C.status(info:match('<div class="d%-cell%-small value status[^"]*">(.-)</div>')),
        cover_url = cover and H.absolute(BASE .. "/", cover) or manga.cover_url,
        url = BASE .. "/manga/" .. check_id(manga),
    }
end

function S:chapters(http, manga)
    local id = check_id(manga)
    local body = detail_page(http, manga)
    local list = H.slice(body, '<div class="chapters">', "</table>")
    local chapters, seen = {}, {}
    for row in list:gmatch("<tr[^>]*>(.-)</tr>") do
        local href, name = row:match('<div class="chapter">%s*<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
        local cid = href and href:match("/manga/[%w%-_.]+%.%d+/([%w%-_.]+)$")
        if cid and not seen[cid] then
            seen[cid] = true
            local title = H.clean(name)
            chapters[#chapters + 1] = { id = id .. "/" .. cid, title = title, url = BASE .. "/manga/" .. id .. "/" .. cid,
                number = C.chapter_number(title),
                date_upload = C.date(H.clean(row:match('<div class="update_time">(.-)</div>') or "")) }
        end
    end
    return chapters
end

function S:pages(http, chapter)
    local id = chapter.id or (chapter.url or ""):match("/manga/([%w%-_.]+%.%d+/[%w%-_.]+)")
    assert(type(id) == "string" and id:match("^[%w%-_.]+%.%d+/[%w%-_.]+$"), "Invalid MangaKatana chapter id")
    local body = document(http, BASE .. "/manga/" .. id)
    -- The reader script names the real array: ...('data-src', thzq)...
    local name = body:match("data%-src['\"]%s*,%s*([%w_]+)")
    local inner = name and body:match("var%s+" .. name .. "%s*=%s*%[([^%[%]]*)%]")
    local pages = {}
    for url in (inner or ""):gmatch("'([^']*)'") do
        url = H.absolute(BASE .. "/", url)
        if url then pages[#pages + 1] = { url = url, headers = referer() } end
    end
    if #pages == 0 then error("MangaKatana returned no chapter images; the site may have changed.", 0) end
    return pages
end

-- Mihon (src/en/mangakatana): setUrlWithoutDomain, SManga.url =
-- "/manga/<slug>.<n>", SChapter.url = "/manga/<slug>.<n>/c<k>".
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.simple({ name = "MangaKatana", lang = "en",
    mpat = "/manga/([%w%-_.]+%.%d+)/?", mprefix = "/manga/",
    cpat = "/manga/([%w%-_.]+%.%d+/[%w%-_.]+)/?", cprefix = "/manga/" })

return S
