-- MangaTown (English). Native Lua adaptation of Keiyoushi's Mangatown
-- extension (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- The reader shows one image per HTML page, so pages() fetches the small
-- mobile reader page for every page (N requests per chapter). Images and
-- covers need the site Referer; cover links are http:// and are upgraded.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")

local BASE = "https://www.mangatown.com"
local MOBILE = "https://m.mangatown.com"
local function referer() return { ["Referer"] = BASE .. "/" } end
local S = {
    id = "mangatown", name = "MangaTown", lang = "en", version = 1, nsfw = false,
    base_url = BASE, supports_latest = true,
    icon_url = "https://static.mangatown.com/v20251117/mangatown/images/favicon.ico",
    description = "Classic English manga reader (MangaHere network) with ranked directory and rich filters.",
}

local GENRES = { "4 Koma", "Action", "Adventure", "Comedy", "Cooking", "Doujinshi", "Drama", "Ecchi", "Fantasy",
    "Gender Bender", "Harem", "Historical", "Horror", "Martial Arts", "Mature", "Mecha", "Music", "Mystery",
    "One Shot", "Psychological", "Reverse Harem", "Romance", "School Life", "Sci Fi", "Shotacon",
    "Slice Of Life", "Smut", "Sports", "Supernatural", "Suspense", "Tragedy", "Vampire", "Webtoons", "Youkai" }
local genre_options, valid_genre = {}, {}
for _, g in ipairs(GENRES) do genre_options[#genre_options + 1] = { g, g }; valid_genre[g] = true end
local DEMOGRAPHICS = { { "Show all", "" }, { "Shounen", "SHOUNEN" }, { "Seinen", "SEINEN" }, { "Shoujo", "SHOUJO" },
    { "Yaoi", "YAOI" }, { "Shoujo Ai", "SHOUJO AI" }, { "Josei", "JOSEI" }, { "Shounen Ai", "SHOUNEN AI" },
    { "Yuri", "YURI" } }
local STATUSES = { { "Show all", "" }, { "Completed", "1" }, { "Ongoing", "0" } }
S.filters = {
    { key = "author", name = "Author", type = "text" },
    { key = "demographic", name = "Demographic", type = "select", default = 1, options = DEMOGRAPHICS },
    { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
    { key = "genre", name = "Genres", type = "multi", options = genre_options },
}
local function valid(options, v)
    if type(v) ~= "string" then return nil end
    for _, o in ipairs(options) do if o[2] == v then return v end end
    return nil
end

local function https(url)
    if not url then return nil end
    url = H.decode(url)
    if url:match("^http://") then url = "https://" .. url:sub(8) end
    return H.absolute(BASE .. "/", url)
end

local function manga_id(href)
    return href and href:match("/manga/([%w_%-.]+)/?") or nil
end

local function document(http, url)
    return H.check(http:get(url, referer()), "MangaTown")
end

local function listing(http, url, page)
    local body = document(http, url)
    local items, seen = {}, {}
    for card in body:gmatch('<li>%s*<a class="manga_cover"(.-)</li>') do
        local href, title = card:match('<[Pp] class="title">%s*<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
        local id = manga_id(href)
        if id and not seen[id] then
            seen[id] = true
            items[#items + 1] = { id = id, title = H.clean(title), url = BASE .. "/manga/" .. id .. "/",
                cover_url = https(card:match('<img[^>]-src="([^"]+)"')), cover_headers = referer() }
        end
    end
    local pager = H.slice(body, '<div class="next-page">', "</div>")
    local nxt = tostring(page + 1)
    local has_next = pager:find("/" .. nxt .. ".htm", 1, true) ~= nil or pager:find("page=" .. nxt .. "&", 1, true) ~= nil
        or pager:find("page=" .. nxt .. '"', 1, true) ~= nil
    return { items = items, has_next = has_next }
end

function S:popular(http, page)
    page = C.page(page)
    return listing(http, BASE .. "/directory/0-0-0-0-0-0/" .. page .. ".htm", page)
end

function S:latest(http, page)
    page = C.page(page)
    return listing(http, BASE .. "/latest/" .. page .. ".htm", page)
end

function S:search(http, query, page, filters)
    page = C.page(page)
    query = H.trim(query or "")
    filters = filters or {}
    if query == "" and not next(filters) then return self:popular(http, page) end
    local url = BASE .. "/search?page=" .. page
    if query ~= "" then url = url .. "&name=" .. H.encode_form(query) .. "&name_method=cw" end
    if type(filters.author) == "string" and H.trim(filters.author) ~= "" then
        url = url .. "&author=" .. H.encode_form(H.trim(filters.author)) .. "&author_method=cw"
    end
    local demo = valid(DEMOGRAPHICS, filters.demographic)
    if demo and demo ~= "" then url = url .. "&demographic=" .. H.encode_form(demo) end
    local genres = filters.genre
    if type(genres) == "string" then genres = { genres } end
    for _, g in ipairs(type(genres) == "table" and genres or {}) do
        if valid_genre[g] then url = url .. "&genres%5B" .. H.encode_form(g) .. "%5D=1" end
    end
    local status = valid(STATUSES, filters.status)
    if status and status ~= "" then url = url .. "&is_completed=" .. status end
    return listing(http, url, page)
end

local function check_id(manga)
    local id = manga.id or manga_id(manga.url)
    assert(type(id) == "string" and id:match("^[%w_%-.]+$"), "Invalid MangaTown manga id")
    return id
end

local cache = {}
local function detail_page(http, manga)
    local id = check_id(manga)
    if cache.id == id and os.time() - cache.time < 60 then return cache.body end
    local body = H.prepare(document(http, BASE .. "/manga/" .. id .. "/"))
    cache = { id = id, body = body, time = os.time() }
    return body
end

function S:details(http, manga)
    local body = detail_page(http, manga)
    local info = H.slice(body, '<div class="article_content">', '<ul class="chapter_list">')
    local function li(label)
        return info:match("<li>%s*<b>" .. label .. "[^<]*</b>(.-)</li>")
    end
    local function links(chunk)
        local out = {}
        for a in (chunk or ""):gmatch("<a[^>]*>(.-)</a>") do C.add_unique(out, H.clean(a)) end
        return out
    end
    local genres = links(li("Genre"))
    for _, d in ipairs(links(li("Demographic"))) do C.add_unique(genres, d) end
    for _, t in ipairs(links(li("Type"))) do C.add_unique(genres, t) end
    local authors, artists = links(li("Author")), links(li("Artist"))
    local status = C.status(H.clean(li("Status") or ""))
    if info:find("has been licensed", 1, true) then status = "cancelled" end
    local desc = body:match('<span id="show"[^>]*>(.-)</span>')
    desc = desc and H.clean(desc:gsub("&nbsp;", " "):gsub("<a[^>]*>%s*HIDE%s*</a>", "")) or nil
    if desc then desc = desc:gsub("%s*HIDE$", "") end
    local title = info:match("<h1[^>]*>(.-)</h1>")
    return {
        title = title and H.clean(title) or manga.title,
        author = #authors > 0 and table.concat(authors, ", ") or nil,
        artist = #artists > 0 and table.concat(artists, ", ") or nil,
        description = desc ~= "" and desc or nil,
        genres = genres,
        status = status,
        cover_url = https(H.slice(info, '<div class="detail_info', "<ul>"):match('<img[^>]-src="([^"]+)"')) or manga.cover_url,
        url = BASE .. "/manga/" .. check_id(manga) .. "/",
    }
end

function S:chapters(http, manga)
    local id = check_id(manga)
    local body = detail_page(http, manga)
    local list = H.slice(body, '<ul class="chapter_list">', "</ul>")
    local chapters, seen = {}, {}
    for item in list:gmatch("<li>(.-)</li>") do
        local href, name = item:match('<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
        local cid = href and href:match("/manga/[%w_%-.]+/([%w_%-.]+/?[%w_%-.]*)/?$")
        if cid then cid = cid:gsub("/$", "") end
        if cid and cid ~= "" and not seen[cid] then
            seen[cid] = true
            local extra = {}
            for cls, text in item:gmatch("<span([^>]*)>(.-)</span>") do
                if not cls:find("time", 1, true) and not cls:find("new", 1, true) then
                    local t = H.clean(text)
                    if t ~= "" then extra[#extra + 1] = t end
                end
            end
            local label = H.clean(name)
            local number = tonumber(cid:match("c(%d+%.?%d*)$"))
            -- "Shokugeki no Soma 315.3" -> "Chapter 315.3: Dessert"
            local title = number and ("Chapter " .. cid:match("c(%d+%.?%d*)$"):gsub("^0+(%d)", "%1")) or label
            local vol = cid:match("^v(%w+)/")
            if vol then title = "Vol. " .. vol .. " " .. title end
            if #extra > 0 then title = title .. ": " .. table.concat(extra, " ") end
            local when = H.clean(item:match('<span class="time">(.-)</span>') or "")
            chapters[#chapters + 1] = { id = id .. "/" .. cid, title = title,
                url = BASE .. "/manga/" .. id .. "/" .. cid .. "/", number = number, date_upload = C.date(when) }
        end
    end
    return chapters
end

local function image_of(body)
    local src = body:match('<img[^>]-src="([^"]+)"[^>]-id="image"') or body:match('<img[^>]-id="image"[^>]-src="([^"]+)"')
    return https(src)
end

function S:pages(http, chapter)
    local id = chapter.id or (chapter.url or ""):match("/manga/(.-)/?$")
    assert(type(id) == "string" and id:match("^[%w_%-.]+/[%w_%-./]+$") and not id:find("..", 1, true),
        "Invalid MangaTown chapter id")
    local first_url = MOBILE .. "/manga/" .. id .. "/"
    local body = H.check(http:get(first_url, referer()), "MangaTown")
    local urls, seen = {}, {}
    for value in body:gmatch('<option value="([^"]+)"') do
        local u = H.absolute(MOBILE .. "/", value)
        if u and not seen[u] and u:find("/manga/" .. id .. "/", 1, true) then
            seen[u] = true
            urls[#urls + 1] = u
        end
    end
    local pages = {}
    local first = image_of(body)
    if first then pages[1] = { url = first, headers = referer() } end
    for i = 2, #urls do
        print(string.format("[MangaTown] page %d/%d", i, #urls))
        io.stdout:flush()
        local img = image_of(H.check(http:get(urls[i], referer()), "MangaTown"))
        if img then pages[#pages + 1] = { url = img, headers = referer() } end
    end
    if #pages == 0 then error("MangaTown returned no chapter images; the site may have changed.", 0) end
    return pages
end

-- Mihon (src/en/mangatown): setUrlWithoutDomain, SManga.url = "/manga/<slug>/",
-- SChapter.url = "/manga/<slug>/[vNN/]cNNN/".
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.new({
    name = "Mangatown", lang = "en",
    manga_id = function(url) return Mi.bare(url):match("^/manga/([%w_%-.]+)/?$") end,
    manga_url = function(id) return "/manga/" .. id .. "/" end,
    chapter_id = function(url)
        local p = Mi.bare(url):gsub("/$", "")
        local id = p:match("^/manga/([%w_%-.]+/[%w_%-.]+)$") or p:match("^/manga/([%w_%-.]+/[%w_%-.]+/[%w_%-.]+)$")
        return id and not id:find("..", 1, true) and id or nil
    end,
    chapter_url = function(id) return "/manga/" .. id .. "/" end,
})

return S
