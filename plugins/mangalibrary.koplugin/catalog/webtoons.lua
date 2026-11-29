-- WEBTOON (English, official). Native Lua adaptation of Keiyoushi's
-- Webtoons.com extension (Apache-2.0): https://github.com/keiyoushi/extensions-source
-- Lists/details/viewer come from www.webtoons.com (desktop markup, so a desktop
-- User-Agent is sent); the episode list from m.webtoons.com's JSON API.
-- Images need the webtoons.com Referer.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "../sources/lib/html.lua")
local C = dofile(HERE .. "../sources/lib/common.lua")

local BASE = "https://www.webtoons.com"
local MOBILE = "https://m.webtoons.com"
local LANG = "en"
local DESKTOP_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
local COOKIE = "ageGatePass=true; locale=" .. LANG .. "; needGDPR=false"
local PAGE_HEADERS = { ["Referer"] = BASE .. "/" }

local S = {
    id = "webtoons", name = "WEBTOON (English)", lang = "en", version = 1, nsfw = false,
    base_url = BASE, supports_latest = true,
    icon_url = "https://webtoons-static.pstatic.net/image/favicon/favicon.ico",
    description = "Official WEBTOON site: Originals and Canvas comics. Long vertical strips; "
        .. "episodes locked behind the app's fast pass are not listed.",
}

local RANKINGS = { "trending", "popular", "originals", "canvas" }
local DAYS = { "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday" }
local day_options = { { "Any", "" } }
for _, d in ipairs(DAYS) do day_options[#day_options + 1] = { d:sub(1, 1):upper() .. d:sub(2), d } end
S.filters = {
    { key = "type", name = "Type", type = "select", default = 1, options = {
        { "All", "" }, { "Originals", "originals" }, { "Canvas", "canvas" } } },
    { key = "day", name = "Update day (Originals)", type = "select", default = 1, options = day_options },
}

local function headers()
    return { ["User-Agent"] = DESKTOP_UA, ["Cookie"] = COOKIE, ["Referer"] = BASE .. "/" }
end

local function document(http, url)
    return H.check(http:get(url, headers()), "WEBTOON")
end

-- Stable id: the series path, e.g. "/en/romance/slug/list?title_no=8167".
local function series_path(url)
    if not url then return nil end
    local path = url:match("^https://www%.webtoons%.com(/.+)$") or url:match("^https://m%.webtoons%.com(/.+)$") or url
    path = H.decode(path)
    if path:match("^/[%w%-]+/[%w%-]+/[%w%-%%]+/list%?title_no=%d+$") then return path end
    return nil
end

local function cards(body)
    local root = H.parse(body, { from = "webtoon_list" })
    local items, seen = {}, {}
    for _, a in ipairs(root:select("ul.webtoon_list li a")) do
        local path = series_path(H.attr(a, "href"))
        local t = H.first(a, ".title") or H.first(a, ".subj")
        local title = t and H.text(t) or ""
        if path and title ~= "" and not seen[path] then
            seen[path] = true
            items[#items + 1] = { id = path, title = title, url = BASE .. path,
                cover_url = H.absolute(BASE .. "/", H.img(H.first(a, "img"))), cover_headers = PAGE_HEADERS }
        end
    end
    return items
end

function S:popular(http, page)
    page = C.page(page)
    local ranking = RANKINGS[page]
    if not ranking then return { items = {}, has_next = false } end
    local body = document(http, BASE .. "/" .. LANG .. "/ranking/" .. ranking)
    return { items = cards(body), has_next = page < #RANKINGS }
end

function S:latest(http, page)
    -- Titles that update today, most recently updated first (like Mihon).
    local day = DAYS[tonumber(os.date("!%w")) + 1]
    if C.page(page) > 1 then return { items = {}, has_next = false } end
    local body = document(http, BASE .. "/" .. LANG .. "/originals/" .. day .. "?sortOrder=UPDATE")
    return { items = cards(body), has_next = false }
end

function S:search(http, query, page, filters)
    query = query or ""
    filters = filters or {}
    page = C.page(page)
    local kind = (filters.type == "originals" or filters.type == "canvas") and filters.type or nil
    if query == "" then
        local day
        for _, d in ipairs(DAYS) do if filters.day == d then day = d end end
        if day then
            return { items = cards(document(http, BASE .. "/" .. LANG .. "/originals/" .. day .. "?sortOrder=UPDATE")),
                has_next = false }
        end
        if kind == "originals" then
            return { items = cards(document(http, BASE .. "/" .. LANG .. "/ranking/originals")), has_next = false }
        end
        if kind == "canvas" then
            return { items = cards(document(http, BASE .. "/" .. LANG .. "/ranking/canvas")), has_next = false }
        end
        return self:popular(http, page)
    end
    local url = BASE .. "/" .. LANG .. "/search" .. (kind and ("/" .. kind) or "") .. "?keyword=" .. H.encode(query)
    if kind and page > 1 then url = url .. "&page=" .. page end
    local body = document(http, url)
    local has_next = kind ~= nil and body:find('aria-current="true"[^>]*>[^<]*</a>%s*<a') ~= nil
    return { items = cards(body), has_next = has_next }
end

local function check_path(manga)
    local path = series_path(manga.id) or series_path(manga.url)
    assert(path, "Invalid WEBTOON series id")
    return path
end

function S:details(http, manga)
    local path = check_path(manga)
    local body = H.prepare(document(http, BASE .. path))
    local header = H.slice(body, 'class="detail_header', 'class="detail_body') or body
    local title = header:match('<h1 class="subj">(.-)</h1>') or header:match('<h3 class="subj">(.-)</h3>')
    local authors = header:match('<div class="author_area">(.-)<button') or header:match('<div class="author_area">(.-)</div>')
    local author
    if authors then
        local names = {}
        for part in H.clean(authors):gmatch("[^,]+") do
            part = H.trim(part):gsub("%s*%.%.%.$", "")
            if part ~= "" and part ~= "..." then names[#names + 1] = part end
        end
        author = table.concat(names, ", ")
    else
        local list = {}
        for a in header:gmatch('<a[^>]-class="author[^"]*"[^>]*>(.-)</a>') do list[#list + 1] = H.clean(a) end
        author = #list > 0 and table.concat(list, ", ") or nil
    end
    local genres = {}
    for g in header:gmatch('<h2 class="genre[^"]*">(.-)</h2>') do C.add_unique(genres, H.clean(g)) end
    for g in header:gmatch('<p class="genre[^"]*">(.-)</p>') do C.add_unique(genres, H.clean(g)) end
    local aside = H.slice(body, "_asideDetail")
    local summary = aside:match('<p class="summary">(.-)</p>')
    local day = H.clean(aside:match('<p class="day_info">(.-)</p>') or "")
    local status = "unknown"
    if day:find("UP", 1, true) or day:find("EVERY", 1, true) then status = "ongoing" end
    if day:find("END", 1, true) or day:find("COMPLETED", 1, true) then status = "completed" end
    if day:find("HIATUS", 1, true) then status = "hiatus" end
    local cover = body:match('<meta property="og:image" content="([^"]+)"')
    return {
        title = title and H.clean(title) or manga.title,
        author = author ~= "" and author or nil,
        description = summary and H.clean(summary, true) or nil,
        genres = genres,
        status = status,
        cover_url = cover and H.absolute(BASE .. "/", cover) or manga.cover_url,
        url = BASE .. path,
    }
end

function S:chapters(http, manga)
    local path = check_path(manga)
    local title_no = path:match("title_no=(%d+)")
    local kind = path:match("^/[%w%-]+/canvas/") and "canvas" or "webtoon"
    local url = MOBILE .. "/api/v1/" .. kind .. "/" .. title_no .. "/episodes?pageSize=99999"
    if kind == "canvas" then url = url .. "&readingLanguageCode=" .. LANG end
    local body = http:get(url, { ["Referer"] = MOBILE .. "/", ["Cookie"] = COOKIE })
    H.check(body, "WEBTOON")
    local data = assert(require("dkjson").decode(body), "WEBTOON returned invalid JSON")
    local list = type(data.result) == "table" and data.result.episodeList or nil
    assert(type(list) == "table", "WEBTOON returned no episode list")
    local chapters = {}
    for i = #list, 1, -1 do -- API is oldest first; return newest first
        local ep = list[i]
        local link = type(ep.viewerLink) == "string" and ep.viewerLink or nil
        local no = tonumber(ep.episodeNo)
        if link and no and link:match("^/[%w%-/%%]+/viewer%?title_no=%d+&episode_no=%d+$") then
            local title = H.clean(type(ep.episodeTitle) == "string" and ep.episodeTitle or ("Episode " .. no))
            local ms = tonumber(ep.exposureDateMillis)
            chapters[#chapters + 1] = { id = link, title = title, url = BASE .. link,
                number = no, date_upload = ms and math.floor(ms / 1000) or nil }
        end
    end
    return chapters
end

function S:pages(http, chapter)
    local url = chapter.url or (chapter.id and BASE .. chapter.id)
    assert(type(url) == "string" and url:match("^https://www%.webtoons%.com/[%w%-/%%]+/viewer%?title_no=%d+&episode_no=%d+$"),
        "Invalid WEBTOON episode URL")
    local body = document(http, url)
    local list = H.slice(body, 'id="_imageList"', "</div>")
    local pages = {}
    for attrs in H.tags(list, "img", "_images") do
        local src = H.absolute(BASE .. "/", H.attr_of(attrs, "data-url"))
        if src then pages[#pages + 1] = { url = src, headers = { ["Referer"] = BASE .. "/" } } end
    end
    if #pages == 0 then error("WEBTOON returned no images (the episode may be app-only or need age verification).") end
    return pages
end

-- Mihon (src/all/webtoons, source "Webtoons.com"): SManga.url = the series
-- path "/en/<genre>/<slug>/list?title_no=<n>" (setUrlWithoutDomain),
-- SChapter.url = the API's viewerLink "/en/.../viewer?title_no=<n>&episode_no=<k>".
-- Both are our ids as they are. Deep-linked entries use
-- "/episodeList?titleNo=<n>" (or "/challenge/episodeList?...") and carry no
-- genre/slug, so they cannot be mapped offline.
local Mi = dofile(HERE .. "../sources/lib/mihon.lua")
S.mihon = Mi.new({
    name = "Webtoons.com", lang = LANG,
    manga_id = function(url) return series_path(Mi.path(url)) end,
    manga_url = function(id) return id end,
    chapter_id = function(url)
        local p = H.decode(Mi.path(url))
        return p:match("^/[%w%-]+/[%w%-]+/[%w%-%%]+/[%w%-%%]+/viewer%?title_no=%d+&episode_no=%d+$")
    end,
    chapter_url = function(id) return id end,
})

return S
