-- Shared adapter for the MangaHere / MangaFox (fanfox.net) engine. Native Lua
-- adaptation of Keiyoushi's Mangahere and MangaFox extensions (Apache-2.0):
-- https://github.com/keiyoushi/extensions-source
-- Listings, details and chapters come from the desktop site. Pages come from
-- the mobile "roll" reader (cookie readway=2), which lists every image of a
-- chapter in one request, so no packed JavaScript has to be evaluated.
-- Licensed series stay listed by the site but their chapters are removed.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "html.lua")
local C = dofile(HERE .. "common.lua")
local Mi = dofile(HERE .. "mihon.lua")

local Base = {}

local TYPES = { { "Any", "0" }, { "Japanese manga", "1" }, { "Korean manhwa", "2" }, { "Chinese manhua", "3" },
    { "European", "4" }, { "American", "5" }, { "Hong Kong", "6" }, { "Other", "7" } }
local COMPLETED = { { "Either", "0" }, { "Ongoing", "1" }, { "Completed", "2" } }
local GENRE_NAMES = { "Action", "Adventure", "Comedy", "Fantasy", "Historical", "Horror", "Martial Arts",
    "Mystery", "Romance", "Shounen Ai", "Supernatural", "Drama", "Shounen", "School Life", "Shoujo",
    "Gender Bender", "Josei", "Psychological", "Seinen", "Slice of Life", "Sci-fi", "Ecchi", "Harem",
    "Shoujo Ai", "Yuri", "Mature", "Tragedy", "Yaoi", "Doujinshi", "Sports", "Adult", "One Shot", "Smut",
    "Mecha", "Shotacon", "Lolicon", "Webtoons" }
local GENRES = {}
for i, g in ipairs(GENRE_NAMES) do GENRES[i] = { g, tostring(i) } end
local function valid(list, v)
    for _, o in ipairs(list) do if o[2] == v then return v end end
    return nil
end

-- o = { id, name, base (https://www.host), mobile (https://m.host),
--       first_page (path of directory page 1), page_path (fmt for N > 1),
--       icon_url, description, version, mihon = { name=, id= } }
function Base.new(o)
    local BASE, MOBILE = o.base, o.mobile
    local COOKIE = "isAdult=1"
    local S = {
        id = o.id, name = o.name, lang = "en", version = o.version or 1, nsfw = false,
        base_url = BASE, supports_latest = true, icon_url = o.icon_url, description = o.description,
        filters = {
            { key = "type", name = "Type", type = "select", default = 1, options = TYPES },
            { key = "status", name = "Completed", type = "select", default = 1, options = COMPLETED },
            { key = "genre", name = "Genres", type = "multi", options = GENRES },
        },
    }
    local function headers(referer)
        return { ["Cookie"] = COOKIE, ["Referer"] = referer or (BASE .. "/") }
    end
    local function image_headers() return { ["Referer"] = BASE .. "/" } end
    local function document(http, url)
        return H.check(http:get(url, headers()), o.name)
    end
    -- Covers are linked as http:// but the CDN also serves HTTPS (with Referer).
    local function https(url)
        if not url then return nil end
        url = H.decode(url):gsub("^http://", "https://")
        return H.absolute(BASE .. "/", url)
    end

    local function cards(body)
        local items, seen = {}, {}
        for href, title, rest in body:gmatch('<a href="([^"]*/manga/[%w_%-]+/)" title="([^"]*)">%s*<img([^>]*)>') do
            local slug = href:match("/manga/([%w_%-]+)/$")
            if slug and rest:find("cover", 1, true) and not seen[slug] then
                seen[slug] = true
                items[#items + 1] = { id = slug, title = H.decode(title), url = BASE .. "/manga/" .. slug .. "/",
                    cover_url = https(H.attr_of(rest, "src")), cover_headers = image_headers() }
            end
        end
        return items
    end
    local function has_next(body)
        local pager = H.between(body, '<div class="pager-list-left">', "</div>")
        if not pager then return false end
        local last
        for href in pager:gmatch('<a[^>]-href="([^"]*)"') do last = href end
        return last ~= nil and not last:find("javascript", 1, true)
    end
    local function listing(http, url)
        local body = document(http, url)
        return { items = cards(body), has_next = has_next(body) }
    end
    local function directory(page, suffix)
        page = C.page(page)
        local path = page == 1 and o.first_page or string.format(o.page_path, page)
        return BASE .. path .. (suffix or "")
    end

    function S:popular(http, page) return listing(http, directory(page)) end
    function S:latest(http, page) return listing(http, directory(page, "?latest")) end

    function S:search(http, query, page, filters)
        query = query or ""
        filters = filters or {}
        if query == "" and not next(filters) then return self:popular(http, page) end
        local genres = filters.genre
        if type(genres) == "string" then genres = { genres } end
        local chosen = {}
        for _, g in ipairs(type(genres) == "table" and genres or {}) do
            if valid(GENRES, g) then chosen[#chosen + 1] = g end
        end
        local url = BASE .. "/search?page=" .. C.page(page) .. "&title=" .. H.encode_form(query)
            .. "&type=" .. (valid(TYPES, filters.type) or "0")
            .. "&st=" .. (valid(COMPLETED, filters.status) or "0")
            .. "&genres=" .. H.encode(table.concat(chosen, ",")) .. "&nogenres=&sort=&stype=1"
        return listing(http, url)
    end

    local function check_slug(manga)
        local slug = (type(manga.id) == "string" and manga.id:match("^[%w_%-]+$"))
            or (manga.url or ""):match("/manga/([%w_%-]+)/?")
        assert(slug, "Invalid " .. o.name .. " manga id")
        return slug
    end

    local cache = {}
    local function detail_page(http, manga)
        local slug = check_slug(manga)
        local hit = cache[slug]
        if hit and os.time() - hit.time < 60 then return hit.body end
        local body = H.prepare(document(http, BASE .. "/manga/" .. slug .. "/"))
        cache = { [slug] = { body = body, time = os.time() } }
        return body
    end

    function S:details(http, manga)
        local body = detail_page(http, manga)
        local info = H.slice(body, 'class="detail-info"', 'class="detail-main"')
        local title = info:match('<span class="detail%-info%-right%-title%-font">(.-)</span>')
        local status = info:match('<span class="detail%-info%-right%-title%-tip">(.-)</span>')
        local authors = {}
        local say = info:match('<p class="detail%-info%-right%-say">(.-)</p>') or ""
        for a in say:gmatch("<a[^>]*>(.-)</a>") do C.add_unique(authors, H.clean(a)) end
        local genres = {}
        local tags = info:match('<p class="detail%-info%-right%-tag%-list">(.-)</p>') or ""
        for g in tags:gmatch("<a[^>]*>(.-)</a>") do C.add_unique(genres, H.clean(g)) end
        local desc = info:match('<p class="fullcontent">(.-)</p>') or info:match('<p class="detail%-info%-right%-content">(.-)</p>')
        local cover = info:match('<img class="detail%-info%-cover%-img" src="([^"]+)"')
        return {
            title = title and H.clean(title) or manga.title,
            author = #authors > 0 and table.concat(authors, ", ") or nil,
            description = desc and H.clean(desc, true) or nil,
            genres = genres,
            status = C.status(status),
            cover_url = https(cover) or manga.cover_url,
            url = BASE .. "/manga/" .. check_slug(manga) .. "/",
        }
    end

    function S:chapters(http, manga)
        local slug = check_slug(manga)
        local body = detail_page(http, manga)
        local list = H.slice(body, 'id="chapterlist"')
        local chapters, seen = {}, {}
        for href, inner in list:gmatch('<a href="([^"]*/manga/' .. slug:gsub("%-", "%%-") .. '/[^"]+)"[^>]*>(.-)</a>') do
            local path = href:match("/manga/(" .. slug:gsub("%-", "%%-") .. "/[%w_%./%-]+%.html)$")
            if path and not seen[path] then
                seen[path] = true
                local main = inner:match('<p class="title3">(.-)</p>')
                    or inner:match('<div class="detail%-main%-list%-main">%s*<p[^>]*>(.-)</p>')
                local title = H.clean(main or inner)
                local date = inner:match('<p class="title2">(.-)</p>')
                local d = date and H.clean(date)
                local when = d and (d:find("Today", 1, true) and os.time() or C.date(d))
                chapters[#chapters + 1] = { id = path, title = title, url = BASE .. "/manga/" .. path,
                    number = C.chapter_number(title) or C.chapter_number(path:match("/c([%d%.]+)/")),
                    date_upload = when }
            end
        end
        -- Licensed series keep their desktop chapter list, but every chapter is
        -- empty. The small mobile title page says so; check it like Mihon does,
        -- so the reader sees "no chapters" instead of failing downloads.
        if #chapters > 0 then
            local mobile = http:get(MOBILE .. "/manga/" .. slug .. "/", headers(MOBILE .. "/"))
            if mobile:find("has been licensed", 1, true) then
                print("[" .. o.name .. "] " .. slug .. " is licensed; chapters were removed by the site")
                io.stdout:flush()
                return {}
            end
        end
        return chapters
    end

    function S:pages(http, chapter)
        local path = chapter.id
        assert(type(path) == "string" and path:match("^[%w_%-]+/[%w_%./%-]+%.html$") and not path:find("..", 1, true),
            "Invalid " .. o.name .. " chapter id")
        local body = H.check(http:get(MOBILE .. "/roll_manga/" .. path,
            { ["Cookie"] = COOKIE .. "; readway=2", ["Referer"] = MOBILE .. "/" }), o.name)
        -- Every page is an <img data-original=".../store/manga/..."> after #viewer,
        -- separated by "n/N" page counters.
        local viewer = body:find('id="viewer"', 1, true) and H.slice(body, 'id="viewer"', "</section>") or ""
        local pages, seen = {}, {}
        for attrs in H.tags(viewer, "img", "data-original") do
            local url = https(H.attr_of(attrs, "data-original"))
            if url and url:find("/store/manga/", 1, true) and not seen[url] then
                seen[url] = true
                pages[#pages + 1] = { url = url, headers = { ["Referer"] = MOBILE .. "/" } }
            end
        end
        if #pages == 0 then
            if body:find("has been licensed", 1, true) then
                error("This series has been licensed and removed from " .. o.name .. ".", 0)
            end
            error(o.name .. " returned no chapter images; the site may have changed.", 0)
        end
        return pages
    end

    -- Mihon (src/en/mangahere, src/en/mangafox): setUrlWithoutDomain, so
    -- SManga.url = "/manga/<slug>/", SChapter.url = "/manga/<slug>/[vNN/]cNNN/1.html".
    S.mihon = Mi.new(Mi.merge({
        name = o.name, lang = "en",
        manga_id = function(url) return Mi.bare(url):match("^/manga/([%w_%-]+)/?$") end,
        manga_url = function(id) return "/manga/" .. id .. "/" end,
        chapter_id = function(url)
            local p = Mi.bare(url):match("^/manga/([%w_%-]+/[%w_%./%-]+%.html)$")
            return p and not p:find("..", 1, true) and p or nil
        end,
        chapter_url = function(id) return "/manga/" .. id end,
    }, o.mihon))

    return S
end

return Base
