-- Native Lua adaptation of Keiyoushi's WeebCentral extension (Apache-2.0).
-- See NOTICE.md in this directory. This module does not execute Android APKs.
-- The upstream one-request-per-two-seconds limit is enforced in http.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "lib/html.lua")
local C = dofile(HERE .. "lib/common.lua")
local Mi = dofile(HERE .. "lib/mihon.lua")

local BASE = "https://weebcentral.com"
local Source = {
    id = "weebcentral", name = "WeebCentral (English, experimental)", lang = "en", version = 2,
    nsfw = false, base_url = BASE, supports_latest = true, rate_limit = 2,
    icon_url = BASE .. "/static/images/apple-touch-icon.png",
    description = "Large English manga/manhwa catalogue (successor of MangaSee). Uses its search API; rate limited to one request every two seconds.",
}
local HEADERS = { ["Referer"] = BASE .. "/" }

local function absolute(url)
    local resolved = H.absolute(BASE .. "/", url)
    if not resolved or not resolved:match("^https://") then error("WeebCentral returned an invalid URL") end
    return resolved
end

local function parse(body)
    H.check(body, "WeebCentral")
    return H.parse(body)
end

local numbered_labels = {
    act = true, battle = true, case = true, egg = true, episode = true,
    knot = true, lesson = true,
}

local function chapter_number(title)
    local lower = title:lower()
    -- A season-local chapter number is not a global reading position.
    if lower:match("season%s*%d") or title:match("[Ss]%s*%d") then return nil end
    local number = lower:match("chapter%s+(%d+%.?%d*)")
    if number then return tonumber(number) end
    -- Some series name their chapters "Egg 234", "Act 60", etc. The
    -- previous Chapter-only parser reversed these lists and chose the latest.
    local label, value = lower:match("^%s*(%a+)%s+(%d+%.?%d*)%s*$")
    if numbered_labels[label] then return tonumber(value) end
    return nil
end

local function opt(filters, key, valid, default)
    local v = filters and filters[key]
    if type(v) == "string" and valid[v] then return v end
    return default
end

local SORTS = { ["Best Match"] = true, Alphabet = true, Popularity = true, Subscribers = true,
    ["Recently Added"] = true, ["Latest Updates"] = true }
local TRI = { Any = true, True = true, False = true }
local STATUSES = { "Ongoing", "Complete", "Hiatus", "Canceled" }
local TYPES = { "Manga", "Manhwa", "Manhua", "OEL" }
local TAGS = { "Action", "Adult", "Adventure", "Comedy", "Doujinshi", "Drama", "Ecchi", "Fantasy",
    "Gender Bender", "Harem", "Hentai", "Historical", "Horror", "Isekai", "Josei", "Lolicon",
    "Martial Arts", "Mature", "Mecha", "Mystery", "Psychological", "Romance", "School Life",
    "Sci-fi", "Seinen", "Shotacon", "Shoujo", "Shoujo Ai", "Shounen", "Shounen Ai", "Slice of Life",
    "Smut", "Sports", "Supernatural", "Tragedy", "Yaoi", "Yuri", "Other" }

local function options(list)
    local out = {}
    for _, v in ipairs(list) do out[#out + 1] = { v, v } end
    return out
end

Source.filters = {
    { key = "sort", name = "Sort", type = "select", default = 1, options = {
        { "Popularity", "Popularity" }, { "Latest updates", "Latest Updates" }, { "Best match", "Best Match" },
        { "Subscribers", "Subscribers" }, { "Recently added", "Recently Added" }, { "Alphabet", "Alphabet" },
    } },
    { key = "order", name = "Order", type = "select", default = 1, options = {
        { "Descending", "Descending" }, { "Ascending", "Ascending" } } },
    { key = "official", name = "Official translation", type = "select", default = 1, options = {
        { "Any", "Any" }, { "Yes", "True" }, { "No", "False" } } },
    { key = "adult", name = "Adult content", type = "select", default = 1, options = {
        { "Any", "Any" }, { "Yes", "True" }, { "No", "False" } } },
    { key = "status", name = "Status", type = "multi", options = options(STATUSES) },
    { key = "type", name = "Type", type = "multi", options = options(TYPES) },
    { key = "genre", name = "Tags", type = "multi", options = options(TAGS) },
}

local function allowed(list)
    local set = {}
    for _, v in ipairs(list) do set[v] = true end
    return set
end
local VALID = { status = allowed(STATUSES), type = allowed(TYPES), genre = allowed(TAGS) }
local PARAM = { status = "included_status", type = "included_type", genre = "included_tag" }

function Source:search(http, query, page, filters)
    page = C.page(page)
    query = (query or ""):gsub("[!#:(),%-]", " "):match("^%s*(.-)%s*$")
    local sort = opt(filters, "sort", SORTS, query == "" and "Popularity" or "Best Match")
    local url = BASE .. "/search/data?text=" .. H.encode(query)
        .. "&sort=" .. H.encode(sort)
        .. "&order=" .. H.encode(opt(filters, "order", { Descending = true, Ascending = true }, "Descending"))
        .. "&official=" .. opt(filters, "official", TRI, "Any") .. "&anime=Any"
        .. "&adult=" .. opt(filters, "adult", TRI, "Any")
    for _, key in ipairs({ "status", "type", "genre" }) do
        local values = filters and filters[key]
        if type(values) == "string" then values = { values } end
        for _, v in ipairs(type(values) == "table" and values or {}) do
            if VALID[key][v] then url = url .. "&" .. PARAM[key] .. "=" .. H.encode(v) end
        end
    end
    url = url .. "&limit=32&offset=" .. ((page - 1) * 32) .. "&display_mode=Full%20Display"
    local root = parse(http:get(url, HEADERS))
    local items, seen = {}, {}
    for _, node in ipairs(root:select("article > section > a")) do
        local href = node.attributes.href or ""
        local id = href:match("/series/([%w_-]+)")
        if id and not seen[id] then
            local title
            for _, div in ipairs(node:select("div")) do
                if not div.attributes.class then title = H.text(div) end
            end
            title = title or H.text(node)
            if title ~= "" then
                local cover_url
                local source = node:select("source")[1]
                local image = node:select("img")[1]
                local raw = source and H.attr(source, "srcset") or image and H.attr(image, "src")
                if raw then
                    raw = H.srcset_first(raw)
                    if raw then
                        raw = raw:gsub("/small/", "/normal/"):gsub("small", "normal")
                        local ok, resolved = pcall(absolute, raw)
                        if ok then cover_url = resolved end
                    end
                end
                items[#items + 1] = { id = id, title = title, url = absolute(href),
                    cover_url = cover_url }
                seen[id] = true
            end
        end
    end
    return { items = items, has_next = #root:select("button") > 0 }
end

function Source:popular(http, page)
    return self:search(http, "", page, { sort = "Popularity" })
end

function Source:latest(http, page)
    return self:search(http, "", page, { sort = "Latest Updates" })
end

local function series_id(manga)
    local id = manga.id or (manga.url or ""):match("/series/([%w_-]+)")
    assert(id and id:match("^[%w_-]+$"), "Invalid WeebCentral series ID")
    return id
end

-- Value of a "<strong>Label</strong> ..." list entry on the series page.
local function field(body, label)
    local s = body:find("<strong>" .. label, 1, true)
    if not s then return nil end
    local e = body:find("</li>", s, true) or #body
    return body:sub(s, e)
end

local function links(chunk)
    local out = {}
    for text in (chunk or ""):gmatch("<a[^>]*>(.-)</a>") do
        C.add_unique(out, H.clean(text))
    end
    return out
end

function Source:details(http, manga)
    local id = series_id(manga)
    local url = manga.url and manga.url:match("^https://weebcentral%.com/series/") and manga.url
        or (BASE .. "/series/" .. id)
    local body = H.check(http:get(url, HEADERS), "WeebCentral")
    body = H.prepare(body)
    local title = body:match('<h1[^>]*class="hidden md:block[^"]*"[^>]*>(.-)</h1>') or body:match("<h1[^>]*>(.-)</h1>")
    local genres = links(field(body, "Tags"))
    for _, t in ipairs(links(field(body, "Type"))) do C.add_unique(genres, t) end
    local desc = field(body, "Description")
    desc = desc and desc:match("<p[^>]*>(.-)</p>")
    local status = links(field(body, "Status"))[1]
    local cover = body:match('<source srcset="([^"]+)"') or body:match('<img src="([^"]+cover[^"]+)"')
    return {
        title = title and H.clean(title) or manga.title,
        author = table.concat(links(field(body, "Author")), ", "),
        description = desc and H.clean(desc, true) or nil,
        genres = genres,
        status = C.status(status and status:gsub("^Complete$", "Completed")),
        cover_url = cover and absolute(H.srcset_first(H.decode(cover))) or manga.cover_url,
        url = url,
    }
end

function Source:chapters(http, manga)
    local id = series_id(manga)
    local body = H.check(http:get(BASE .. "/series/" .. id .. "/full-chapter-list", HEADERS), "WeebCentral")
    -- Long series return megabytes of markup; a linear pattern scan is far
    -- cheaper than building a DOM on an e-reader.
    body = body:gsub("<svg.-</svg>", "")
    local chapters, seen = {}, {}
    local pos = 1
    while true do
        local s, e, href = body:find('<a[^>]-href="([^"]*/chapters/[%w_-]+)"[^>]*>', pos)
        if not s then break end
        local close = body:find("</a>", e, true) or #body
        local inner = body:sub(e + 1, close - 1)
        pos = close + 1
        local chapter_id = href:match("/chapters/([%w_-]+)")
        if chapter_id and not seen[chapter_id] then
            local title
            -- First non-empty leaf <span>: the label; later spans are badges.
            for text in inner:gmatch("<span[^>]*>([^<]*)</span>") do
                local t = H.clean(text)
                if t ~= "" then title = t; break end
            end
            title = title or H.clean(inner)
            local datetime = inner:match('datetime="([^"]+)"')
            local official = false
            for src in inner:gmatch('<img[^>]-src="([^"]*)"') do
                if src:lower():find("official", 1, true) then official = true end
            end
            chapters[#chapters + 1] = {
                id = chapter_id, title = title, url = absolute(H.decode(href)), number = chapter_number(title),
                date_upload = C.date(datetime), scanlator = official and "Official" or nil,
            }
            seen[chapter_id] = true
        end
    end
    if #chapters == 0 then error("WeebCentral returned no readable chapters; the site may have changed or blocked this request.") end
    return chapters
end

function Source:pages(http, chapter)
    local id = chapter.id or (chapter.url or ""):match("/chapters/([%w_-]+)")
    assert(id and id:match("^[%w_-]+$"), "Invalid WeebCentral chapter ID")
    local chapter_url = BASE .. "/chapters/" .. id
    local root = parse(http:get(chapter_url .. "/images?is_prev=False&reading_style=long_strip", HEADERS))
    local pages = {}
    for _, section in ipairs(root:select("section[x-data]")) do
        if (section.attributes["x-data"] or ""):find("scroll", 1, true) then
            for _, img in ipairs(section:select("img")) do
                -- Match the extension's direct-child selector, excluding decorations.
                if img.parent == section and img.attributes.src then
                    pages[#pages + 1] = { url = absolute(img.attributes.src), headers = {
                        ["Referer"] = chapter_url, ["Accept"] = "image/jpeg,image/png,image/webp,*/*",
                    } }
                end
            end
        end
    end
    if #pages == 0 then error("WeebCentral returned no chapter images; the site may have changed or blocked this request.") end
    return pages
end

-- Mihon (src/en/weebcentral): SManga.url = "/series/<id>/<title-slug>",
-- SChapter.url = "/chapters/<id>". Our ids drop the title slug; new urls keep
-- it when our stored web url has one, else "/series/<id>" (the extension only
-- reads the id segment).
local function series_id(url) return Mi.bare(url):match("^/series/([%w_%-]+)") end
Source.mihon = Mi.new({
    name = "Weeb Central", lang = "en",
    manga_id = series_id,
    manga_url = function(id, manga)
        local p = Mi.bare(manga.url)
        if p and series_id(p) == id then return p end
        return "/series/" .. id -- mihon: unverified (Mihon matches entries by exact url)
    end,
    chapter_id = function(url) return Mi.bare(url):match("^/chapters/([%w_%-]+)/?$") end,
    chapter_url = function(id) return "/chapters/" .. id end,
})

return Source
