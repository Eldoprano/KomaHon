-- MangaThemesia (WordPress "mangareader"/"mangastream" theme) source factory.
-- Native Lua adaptation of Keiyoushi's lib-multisrc/mangathemesia (Apache-2.0):
-- https://github.com/keiyoushi/extensions-source
--
-- Theme.new{ id=, name=, base_url=, lang=, version=, nsfw=, icon_url=,
--   description=, manga_dir="/manga", mihon={ name=, id=, version_id= } }
--   returns a contract-v2 source table.
-- Listing: <dir>/?page=N&order=popular|update|title...  (cards .bs .bsx)
-- Details/chapters: one series page (#chapterlist li[data-num]); locked/paid
-- chapters without a link are skipped. Pages: ts_reader.run({...}) JSON,
-- falling back to #readerarea <img>. Images and covers get the site Referer.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "html.lua")
local C = dofile(HERE .. "common.lua")
local json = require("dkjson")
local Mi = dofile(HERE .. "mihon.lua")

local Theme = {}

-- Case-insensitive Lua pattern for a plain word ("Status" -> "[Ss][Tt]...").
local function ci(word)
    return (word:gsub("%a", function(c) return "[" .. c:upper() .. c:lower() .. "]" end))
end
Theme.ci = ci

local function empty(v)
    if not v then return nil end
    v = H.clean(v)
    local l = v:lower()
    if v == "" or v == "-" or l == "n/a" or l == "unknown" or l == "?" then return nil end
    return v
end

-- Value of an info field. Handles the three layouts the theme ships:
--   <table class="infotable"><tr><td>Label</td><td>value</td></tr>
--   <div class="imptdt">Label <i>value</i></div> (or <h1>Label</h1>, <a>value</a>)
--   <div class="fmed"><b>Label</b><span>value</span></div>
local function field(body, labels)
    for _, label in ipairs(labels) do
        local p = ci(label)
        local v = body:match("<td>%s*" .. p .. "[^<]*</td>%s*<td>(.-)</td>")
            or body:match("<td>%s*" .. p .. "[^<]*</td>%s*</td>%s*<td>(.-)</td>")
        if empty(v) then return empty(v) end
        v = body:match("<b>%s*" .. p .. "[^<]*</b>%s*<span[^>]*>(.-)</span>")
        if empty(v) then return empty(v) end
    end
    for chunk in body:gmatch('class="imptdt">(.-)</div>') do
        local head = H.clean(chunk:match("^(.-)<[ia][%s>]") or "")
        for _, label in ipairs(labels) do
            if head:lower():find(label:lower(), 1, true) then
                local v = chunk:match("<i[^>]*>(.-)</i>") or chunk:match("<a[^>]*>(.-)</a>")
                if empty(v) then return empty(v) end
            end
        end
    end
    return nil
end
Theme.field = field

local function titlecase(s)
    return (s:gsub("^%l", string.upper):gsub("([%s%-])(%l)", function(a, b) return a .. b:upper() end))
end

local ORDERS = { { "Popular", "popular" }, { "Latest update", "update" }, { "Latest added", "latest" },
    { "A-Z", "title" }, { "Z-A", "titlereverse" }, { "Default", "" } }
local STATUSES = { { "All", "" }, { "Ongoing", "ongoing" }, { "Completed", "completed" },
    { "Hiatus", "hiatus" }, { "Dropped", "dropped" } }
local TYPES = { { "All", "" }, { "Manga", "Manga" }, { "Manhwa", "Manhwa" }, { "Manhua", "Manhua" },
    { "Comic", "Comic" } }
local function valid(options, v)
    for _, o in ipairs(options) do if o[2] == v then return v end end
    return nil
end

function Theme.new(o)
    local BASE = o.base_url:gsub("/$", "")
    local DIR = o.manga_dir or "/manga"
    local host = BASE:match("^https://([^/]+)")
    local S = {
        id = o.id, name = o.name, lang = o.lang or "en", version = o.version or 1, nsfw = o.nsfw or false,
        base_url = BASE, supports_latest = true, icon_url = o.icon_url,
        description = o.description or (o.name .. " (MangaThemesia WordPress site)."),
        filters = {
            { key = "sort", name = "Order", type = "select", default = 1, options = ORDERS },
            { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
            { key = "type", name = "Type", type = "select", default = 1, options = TYPES },
        },
    }
    local function referer() return { ["Referer"] = BASE .. "/" } end
    local function get(http, url)
        return H.check(http:get(url, referer()), o.name)
    end

    -- Slug of a series URL under the manga directory (the persisted id).
    local function slug(url)
        if not url then return nil end
        local path = H.path(url):gsub("[?#].*$", "")
        return path:match("^" .. DIR:gsub("%-", "%%-") .. "/([^/]+)/?$") or path:match("/([^/]+)/?$")
    end

    local function cards(body)
        local items, seen = {}, {}
        body = H.prepare(body)
        local pos = 1
        while true do
            local s, e = body:find('class="bsx"', pos, true)
            if not s then break end
            local stop = body:find('class="bsx"', e, true) or #body
            local card = body:sub(e + 1, stop - 1)
            pos = e + 1
            -- Skip light novels mixed into the listing.
            if not card:find("novelabel", 1, true) then
                local attrs = card:match("<a([^>]*)>")
                local href = attrs and H.attr_of(" " .. attrs, "href")
                local url = href and H.absolute(BASE .. "/", href)
                local id = url and url:find(host, 1, true) and slug(url)
                local title = card:match('<div class="tt"[^>]*>(.-)</div>')
                title = (title and H.clean(title) ~= "" and H.clean(title)) or (attrs and H.attr_of(" " .. attrs, "title"))
                if id and title and title ~= "" and not seen[id] then
                    seen[id] = true
                    local img = card:match("<img([^>]*)>")
                    local cover = img and (H.attr_of(" " .. img, "data-lazy-src") or H.attr_of(" " .. img, "data-src")
                        or H.attr_of(" " .. img, "data-cfsrc") or H.attr_of(" " .. img, "src"))
                    items[#items + 1] = { id = id, title = title, url = url,
                        cover_url = cover and H.absolute(BASE .. "/", cover), cover_headers = referer() }
                end
            end
        end
        local pag = body:match('<div class="pagination">(.-)</div>') or body:match('<div class="hpage">(.-)</div>') or ""
        local has_next = pag:find('class="next', 1, true) ~= nil or pag:find('class="r"', 1, true) ~= nil
        return { items = items, has_next = has_next }
    end
    S._cards = cards

    function S:search(http, query, page, filters)
        filters = filters or {}
        local url = BASE .. DIR .. "/?page=" .. C.page(page)
        if query and query ~= "" then url = url .. "&title=" .. H.encode_form(query) end
        local status, type_ = valid(STATUSES, filters.status), valid(TYPES, filters.type)
        if status and status ~= "" then url = url .. "&status=" .. status end
        if type_ and type_ ~= "" then url = url .. "&type=" .. type_ end
        local order = valid(ORDERS, filters.sort)
        if not order and (not query or query == "") then order = "popular" end
        if order and order ~= "" then url = url .. "&order=" .. order end
        return cards(get(http, url))
    end

    function S:popular(http, page) return self:search(http, "", page, { sort = "popular" }) end
    function S:latest(http, page) return self:search(http, "", page, { sort = "update" }) end

    local function series_url(manga)
        local url = manga.url
        if url and url:match("^https://") and url:find(host, 1, true) then return url end
        local id = manga.id or slug(url)
        assert(type(id) == "string" and id:match("^[%w%-_.%%]+$"), "Invalid " .. o.name .. " series id")
        return BASE .. DIR .. "/" .. id .. "/"
    end

    -- details() and chapters() share one page; keep it briefly.
    local cache = {}
    local function series_page(http, manga)
        local url = series_url(manga)
        if cache.url == url and os.time() - cache.time < 60 then return cache.body end
        local body = H.prepare(get(http, url))
        cache = { url = url, body = body, time = os.time() }
        return body
    end

    function S:details(http, manga)
        local body = series_page(http, manga)
        local info = H.slice(body, 'itemtype="http://schema.org/CreativeWorkSeries"', 'id="chapterlist"')
        if #info == #body then info = H.slice(body, 'class="main-info"', 'id="chapterlist"') end
        local title = info:match('<h1 class="entry%-title"[^>]*>(.-)</h1>') or info:match("<h1[^>]*>(.-)</h1>")
        local desc
        local s, e = info:find('itemprop="description"[^>]*>')
        if s then
            local stop = info:find("</div>", e, true) or #info
            desc = H.clean(info:sub(e + 1, stop - 1), true)
        end
        local genres = {}
        for _, marker in ipairs({ 'class="mgen"', 'class="seriestugenre"', 'class="gnr"' }) do
            local block = H.between(info, marker, "</div>")
            for g in (block or ""):gmatch("<a[^>]*>(.-)</a>") do
                g = H.clean(g)
                if g ~= "" then C.add_unique(genres, titlecase(g)) end
            end
        end
        local type_ = field(info, { "Type" })
        if type_ then C.add_unique(genres, titlecase(type_)) end
        local cover
        local thumb = H.between(info, 'class="thumb"', "</div>")
        local img = thumb and thumb:match("<img([^>]*)>")
        if img then
            cover = H.attr_of(" " .. img, "data-lazy-src") or H.attr_of(" " .. img, "data-src") or H.attr_of(" " .. img, "src")
        end
        return {
            title = title and H.clean(title) or manga.title,
            author = field(info, { "Author", "Mangaka" }),
            artist = field(info, { "Artist" }),
            description = desc ~= "" and desc or nil,
            genres = genres,
            status = C.status(field(info, { "Status" })),
            cover_url = cover and H.absolute(BASE .. "/", cover) or manga.cover_url,
            url = series_url(manga),
        }
    end

    function S:chapters(http, manga)
        local body = series_page(http, manga)
        local list = H.slice(body, 'id="chapterlist"')
        local chapters, seen = {}, {}
        local pos = 1
        while true do
            local s, e, num = list:find('<li data%-num="([^"]*)"[^>]*>', pos)
            if not s then break end
            local stop = list:find("</li>", e, true) or #list
            local item = list:sub(e + 1, stop - 1)
            pos = stop + 1
            local attrs = item:match("<a([^>]*)>") or ""
            local href = H.attr_of(" " .. attrs, "href")
            local url = href and H.absolute(BASE .. "/", href)
            -- Paid/locked chapters have no link (or a login modal); they cannot be read.
            local locked = not url or attrs:find("lockedChapterModal", 1, true) or attrs:find("data-coin", 1, true)
            if not locked and url:find(host, 1, true) then
                local id = H.path(url):gsub("^/", ""):gsub("/$", "")
                if id ~= "" and not seen[id] then
                    seen[id] = true
                    local name = item:match('<span class="chapternum"[^>]*>(.-)</span>')
                        or item:match('class="lch"[^>]*>%s*<a[^>]*>(.-)</a>')
                    name = H.clean(name or item:match("<a[^>]*>(.-)</a>") or "")
                    if name == "" then name = "Chapter " .. num end
                    local date = item:match('<span class="chapterdate"[^>]*>(.-)</span>')
                    chapters[#chapters + 1] = {
                        id = id, title = name, url = url,
                        number = tonumber(num:match("^%s*(%d+%.?%d*)")) or C.chapter_number(name),
                        date_upload = C.date(date and H.clean(date), o.date_order),
                    }
                end
            end
        end
        if chapters[1] and not chapters[1].date_upload then
            local modified = body:match('itemprop="dateModified"[^>]-datetime="([^"]+)"')
            chapters[1].date_upload = C.date(modified)
        end
        return chapters
    end

    function S:pages(http, chapter)
        local url = chapter.url
        if not (url and url:match("^https://") and url:find(host, 1, true)) then
            assert(type(chapter.id) == "string" and chapter.id:match("^[%w%-_.%%/]+$"), "Invalid chapter id")
            url = BASE .. "/" .. chapter.id .. "/"
        end
        local body = get(http, url)
        local images = {}
        local script = body:match("ts_reader%.run%((%b{})%)")
        if not script then
            -- Some sites ship the reader call as a base64 data: script.
            local b64 = body:match('src="data:text/javascript;base64,(dHNfcmVhZGVyLnJ1bih7[^"]+)"')
            if b64 then
                local ok, mime = pcall(require, "mime")
                if ok and mime.unb64 then script = (mime.unb64(b64) or ""):match("ts_reader%.run%((%b{})%)") end
            end
        end
        if script then
            local data = json.decode(script)
            local src = type(data) == "table" and type(data.sources) == "table" and data.sources[1]
            for _, u in ipairs(type(src) == "table" and type(src.images) == "table" and src.images or {}) do
                if type(u) == "string" then images[#images + 1] = u end
            end
        end
        if #images == 0 then
            local area = H.prepare(body):match('id="readerarea"[^>]*>(.-)</div>') or ""
            for attrs in H.tags(area, "img") do
                local u = H.attr_of(attrs, "data-lazy-src") or H.attr_of(attrs, "data-src") or H.attr_of(attrs, "src")
                if u and not u:match("^data:") then images[#images + 1] = u end
            end
        end
        local pages = {}
        for _, u in ipairs(images) do
            u = H.absolute(BASE .. "/", u)
            if u and u:match("^https://") then
                pages[#pages + 1] = { url = u, headers = { ["Referer"] = BASE .. "/",
                    ["Accept"] = "image/webp,image/png,image/jpeg,*/*" } }
            end
        end
        if #pages == 0 then error(o.name .. " returned no chapter images (locked, removed, or the site changed).", 0) end
        return pages
    end

    -- Mihon (lib-multisrc/mangathemesia): SManga.url = "<dir>/<slug>/" and
    -- SChapter.url = "/<chapter-slug>/" (setUrlWithoutDomain). Locked chapters
    -- are stored as "#locked-<id>" or "/?p=<id>"; they have no id here.
    -- Older entries may use another directory (sites move /manga/ <-> /series/),
    -- so any single directory is accepted.
    S.mihon = Mi.new(Mi.merge({
        name = o.name, lang = S.lang,
        manga_id = function(url)
            local slug = Mi.bare(url):match("^/[^/]+/([^/]+)/?$")
            return slug and slug:match("^[%w%-_.%%]+$")
        end,
        manga_url = function(id) return DIR .. "/" .. id .. "/" end,
        chapter_id = function(url)
            local path = Mi.path(url)
            if path:find("[?#]") then return nil end
            local id = path:gsub("^/", ""):gsub("/$", "")
            return id:match("^[%w%-_.%%/]+$")
        end,
        chapter_url = function(id) return "/" .. id .. "/" end,
    }, o.mihon))

    return S
end

return Theme
