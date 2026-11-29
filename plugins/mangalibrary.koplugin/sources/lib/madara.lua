-- Generic Madara (WordPress "WP Manga" theme) source factory, a native Lua
-- adaptation of Keiyoushi's lib-multisrc/madara (Apache-2.0):
-- https://github.com/keiyoushi/extensions-source/tree/main/lib-multisrc/madara
--
-- Madara.new{ id=, name=, base_url=, lang=, version=, nsfw=, icon_url=,
--   description=, manga_path="manga" (archive directory, e.g. "serie"),
--   chapter_mode="auto"|"page"|"ajax"|"admin", date_order="mdy"|"dmy",
--   search=function(self, http, query, page) (optional override),
--   page_selector_start = plain marker where page images start (optional),
--   mihon = { name=, id=, version_id=, dir_aliases = { old_dir = true } } }
--
-- IDs: manga id = site path ("/manga/slug/"), chapter id = chapter path. Both
-- are stable and do not depend on list position. Parsing is pattern based
-- (linear scans) so 3000-chapter pages stay cheap on an e-reader.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "html.lua")
local C = dofile(HERE .. "common.lua")
local Mi = dofile(HERE .. "mihon.lua")

local Madara = {}
Madara.VERSION = 1

local SORTS = {
    { "Most views", "views" }, { "Latest update", "latest" }, { "Trending", "trending" },
    { "Rating", "rating" }, { "New", "new-manga" }, { "A-Z", "alphabet" },
}
local VALID_SORT = {}
for _, s in ipairs(SORTS) do VALID_SORT[s[2]] = true end

-- Best image URL from an <img> attribute string (lazy-loading aware).
function Madara.img_from_attrs(attrs)
    if not attrs then return nil end
    for _, name in ipairs({ "data-src", "data-lazy-src", "data-lzl-src", "data-cfsrc", "data-manga-src" }) do
        local v = H.attr_of(attrs, name)
        if v and v ~= "" and not v:match("^data:") then return v end
    end
    local set = H.attr_of(attrs, "data-srcset") or H.attr_of(attrs, "srcset")
    if set then
        -- Largest candidate by "NNNw"/"Nx" descriptor.
        local best, best_w
        for part in set:gmatch("[^,]+") do
            local url, w = part:match("^%s*(%S+)%s+([%d.]+)[wx]")
            url = url or part:match("^%s*(%S+)")
            w = tonumber(w) or 0
            if url and (not best_w or w > best_w) then best, best_w = url, w end
        end
        if best then return best end
    end
    local src = H.attr_of(attrs, "src")
    if src and not src:match("^data:") then return src end
    return nil
end

-- Madara dates: "January 2, 2024", "16.01.2026", "Oct 29, 26", "3 hours ago".
function Madara.date(text, order, now)
    if not text then return nil end
    text = H.clean(text)
    if text == "" then return nil end
    local t = C.date(text, order, now)
    if t then return t end
    local mon, day, yy = text:match("^(%a+)%.?%s+(%d%d?),?%s+(%d%d)$")
    local m = mon and C.MONTHS[mon:lower():sub(1, 3)]
    if m then return C.utc(2000 + tonumber(yy), m, tonumber(day)) end
    return nil
end

function Madara.new(o)
    local BASE = assert(o.base_url, "base_url"):gsub("/$", "")
    local DIR = o.manga_path or "manga"
    local S = {
        id = o.id, name = o.name, lang = o.lang or "en", version = (o.version or 1) + Madara.VERSION - 1,
        nsfw = o.nsfw and true or false, base_url = BASE, supports_latest = true,
        icon_url = o.icon_url or (BASE .. "/favicon.ico"),
        description = o.description or (o.name .. " (Madara WordPress site)."),
        filters = { { key = "sort", name = "Sort", type = "select", default = 1, options = SORTS } },
        broken_reason = o.broken_reason,
    }
    local HEADERS = { ["Referer"] = BASE .. "/" }

    local function document(http, url, headers)
        return H.check(http:get(url, headers or HEADERS), S.name)
    end

    local function to_id(url)
        if not url then return nil end
        local abs = H.absolute(BASE .. "/", url)
        if not abs then return nil end
        local origin = BASE:match("^(https?://[^/]+)")
        -- Accept the site host with or without "www.".
        local host = abs:match("^https?://([^/]+)")
        local base_host = origin:match("^https?://([^/]+)")
        if not host or host:gsub("^www%.", "") ~= base_host:gsub("^www%.", "") then return nil end
        local path = H.path(abs):gsub("[?#].*$", "")
        if not path:match("/$") then path = path .. "/" end
        return path
    end
    S._to_id = to_id

    local function check_path(id)
        assert(type(id) == "string" and id:match("^/[%w%-%._~%%/]+/$") and not id:find("..", 1, true),
            "Invalid " .. S.name .. " id")
        return id
    end

    -- Cards from an archive or search page.
    local function cards(body)
        body = H.prepare(body)
        local items, seen = {}, {}
        local markers = { 'class="page-item-detail', "c-tabs-item__content", 'class="manga__item' }
        local starts = {}
        for _, m in ipairs(markers) do
            local pos = 1
            while true do
                local s = body:find(m, pos, true)
                if not s then break end
                starts[#starts + 1] = s
                pos = s + #m
            end
        end
        table.sort(starts)
        for i, s in ipairs(starts) do
            local chunk = body:sub(s, (starts[i + 1] or (s + 12000)) - 1)
            local after = chunk:match('class="post%-title[^"]*"(.*)$') or chunk
            local href, inner = after:match('<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
            local id = to_id(href)
            local title = inner and H.clean(inner) or ""
            if title == "" and href then
                title = H.attr_of(" " .. (after:match('<a([^>]-href="[^"]+"[^>]*)>') or ""), "title") or ""
            end
            if id and title ~= "" and not seen[id] then
                seen[id] = true
                local cover = Madara.img_from_attrs(chunk:match("<img([%s/][^>]*)>"))
                items[#items + 1] = { id = id, title = title, url = BASE .. id,
                    cover_url = H.absolute(BASE .. "/", cover), cover_headers = HEADERS }
            end
        end
        local has_next = body:find("nextpostslink", 1, true) or body:find("navigation-ajax", 1, true)
            or body:find('class="next page-numbers', 1, true) or body:find('rel="next"', 1, true)
            or body:find("nav-previous", 1, true)
        return { items = items, has_next = (has_next and #items > 0) and true or false }
    end
    S._cards = cards

    local function archive(http, page, order)
        page = C.page(page)
        local url = BASE .. "/" .. DIR .. "/" .. (page > 1 and ("page/" .. page .. "/") or "")
            .. "?m_orderby=" .. order
        return cards(document(http, url))
    end

    function S:popular(http, page) return archive(http, page, "views") end
    function S:latest(http, page) return archive(http, page, "latest") end

    function S:search(http, query, page, filters)
        query = H.trim(query or "")
        local sort = filters and VALID_SORT[filters.sort or ""] and filters.sort or nil
        if query == "" then return archive(http, page, sort or "views") end
        if o.search then return o.search(self, http, query, page, sort, cards) end
        page = C.page(page)
        local url = BASE .. "/" .. (page > 1 and ("page/" .. page .. "/") or "") .. "?s=" .. H.encode_form(query)
            .. "&post_type=wp-manga" .. (sort and ("&m_orderby=" .. sort) or "")
        return cards(document(http, url))
    end

    -- Details page, kept briefly so details()+chapters() cost one request.
    local cache = {}
    local function detail_page(http, manga)
        local id = check_path(manga.id or to_id(manga.url))
        local hit = cache[id]
        if hit and os.time() - hit.time < 60 then return hit.body, id end
        local body = H.prepare(document(http, BASE .. id))
        cache = { [id] = { body = body, time = os.time() } }
        return body, id
    end

    -- Pieces of `body` that start at each occurrence of a plain marker.
    local function split(text, marker)
        local out, starts, pos = {}, {}, 1
        while true do
            local st = text:find(marker, pos, true)
            if not st then break end
            starts[#starts + 1] = st
            pos = st + #marker
        end
        for i, st in ipairs(starts) do
            out[i] = text:sub(st + #marker, (starts[i + 1] or math.min(#text + 1, st + 8000)) - 1)
        end
        return out
    end

    local function links(chunk)
        local out = {}
        for text in (chunk or ""):gmatch("<a[^>]*>(.-)</a>") do
            local t = H.clean(text)
            if t ~= "" and not t:lower():find("updating", 1, true) then C.add_unique(out, t) end
        end
        return out
    end

    function S:details(http, manga)
        local body, id = detail_page(http, manga)
        local title = body:match('<div class="post%-title[^"]*">%s*<h%d[^>]*>(.-)</h%d>')
            or body:match('id="manga%-title"[^>]*>%s*<h1[^>]*>(.-)</h1>') or body:match("<h1[^>]*>(.-)</h1>")
        if title then title = title:gsub("<span[^>]*>.-</span>", "") end
        local d = { title = title and H.clean(title) or manga.title, genres = {}, status = "unknown", url = BASE .. id }
        local authors, artists, alt = {}, {}, nil
        for _, chunk in ipairs(split(body, '<div class="post-content_item')) do
            local heading = H.clean(chunk:match('class="summary%-heading[^"]*">(.-)</div>') or ""):lower()
            local value = chunk:match('class="summary%-content[^"]*"[^>]*>(.*)$') or ""
            if heading:find("author", 1, true) or heading:find("writer", 1, true) then
                for _, a in ipairs(links(value)) do C.add_unique(authors, a) end
            elseif heading:find("artist", 1, true) then
                for _, a in ipairs(links(value)) do C.add_unique(artists, a) end
            elseif heading:find("genre", 1, true) or heading:find("tag", 1, true) then
                for _, g in ipairs(links(value)) do C.add_unique(d.genres, g) end
            elseif heading:find("type", 1, true) then
                local t = H.clean((value:gsub("</div>.*$", "")))
                if t ~= "" and #t < 40 then C.add_unique(d.genres, t) end
            elseif heading:find("status", 1, true) then
                d.status = C.status(H.clean((value:gsub("</div>.*$", ""))))
            elseif heading:find("alt", 1, true) then
                alt = H.clean((value:gsub("</div>.*$", "")))
            end
        end
        d.author = #authors > 0 and table.concat(authors, ", ") or nil
        d.artist = #artists > 0 and table.concat(artists, ", ") or nil
        local desc
        for _, marker in ipairs({ 'class="summary__content', 'class="manga-excerpt', 'class="description-summary' }) do
            local s = body:find(marker, 1, true)
            if s then
                local gt = body:find(">", s, true)
                local e = body:find('<div class="c%-', gt) or body:find("</section>", gt, true) or (gt + 6000)
                local text = body:sub(gt + 1, e - 1)
                -- Toonily-style generated SEO paragraphs repeat the metadata.
                text = text:gsub("<p>%s*<strong>[^<]*</strong>%s*%(also known as.*$", "")
                text = H.clean(text, true)
                if text ~= "" then desc = text break end
            end
        end
        if alt and alt ~= "" and alt ~= d.title then
            desc = (desc and (desc .. "\n\n") or "") .. "Alternative: " .. alt
        end
        d.description = desc
        local image = H.between(body, 'class="summary_image', "</div>")
        local cover = image and Madara.img_from_attrs(image:match("<img([%s/][^>]*)>"))
        d.cover_url = cover and H.absolute(BASE .. "/", cover) or manga.cover_url
        return d
    end

    local function parse_chapters(body)
        local chapters, seen = {}, {}
        local pos = 1
        while true do
            local s, e = body:find('<li class="wp%-manga%-chapter', pos)
            if not s then break end
            local close = body:find("</li>", e, true) or #body
            local li = body:sub(e + 1, close - 1)
            pos = close + 1
            local href, inner = li:match('<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
            local id = to_id(href)
            if id and not seen[id] then
                seen[id] = true
                local title = H.clean(inner or "")
                local date_chunk = li:match('class="chapter%-release%-date[^"]*"[^>]*>(.-)</span>') or ""
                local raw = date_chunk:match('<a[^>]-title="([^"]+)"') or date_chunk:match('<img[^>]-alt="([^"]+)"')
                    or date_chunk
                if title == "" then title = id:match("([^/]+)/$") or id end
                chapters[#chapters + 1] = { id = id, title = title, url = BASE .. id,
                    number = C.chapter_number(title), date_upload = Madara.date(raw, o.date_order) }
            end
        end
        return chapters
    end
    S._parse_chapters = parse_chapters

    local XHR = function(referer)
        return { ["X-Requested-With"] = "XMLHttpRequest", ["Referer"] = referer,
            ["Content-Type"] = "application/x-www-form-urlencoded" }
    end

    function S:chapters(http, manga)
        local mode = o.chapter_mode or "auto"
        local body, id = detail_page(http, manga)
        local chapters = {}
        if mode == "auto" or mode == "page" then chapters = parse_chapters(body) end
        if #chapters == 0 and (mode == "auto" or mode == "ajax") then
            local ok, res = pcall(function()
                return http:request({ url = BASE .. id .. "ajax/chapters/", method = "POST", body = "",
                    headers = XHR(BASE .. id) })
            end)
            if ok and type(res) == "string" then chapters = parse_chapters(H.prepare(H.check(res, S.name))) end
        end
        if #chapters == 0 and (mode == "auto" or mode == "admin") then
            local post = body:match('id="manga%-chapters%-holder"[^>]-data%-id="(%d+)"')
                or body:match('class="rating%-post%-id"[^>]-value="(%d+)"')
                or body:match('data%-post="(%d+)"')
            if post then
                local res = http:post_form(BASE .. "/wp-admin/admin-ajax.php",
                    { action = "manga_get_chapters", manga = post }, XHR(BASE .. id))
                chapters = parse_chapters(H.prepare(H.check(res, S.name)))
            end
        end
        return chapters
    end

    function S:pages(http, chapter)
        local id = check_path(chapter.id or to_id(chapter.url))
        local url = BASE .. id
        local body = document(http, url)
        if body:find('id="single-pager"', 1, true) then body = document(http, url .. "?style=list") end
        if body:find('id="chapter-protector-data"', 1, true) then
            error(S.name .. " encrypts this chapter's images (chapter protector); not supported.", 0)
        end
        body = H.prepare(body)
        local start = body:find(o.page_selector_start or 'class="reading-content', 1, true)
            or body:find("read-container", 1, true) or 1
        local stop = body:find('class="c-select-bottom', start, true) or body:find('id="manga-reading-nav-foot"', start, true)
            or body:find("entry-footer", start, true) or #body
        local region = body:sub(start, stop)
        local pages, seen = {}, {}
        local function add(attrs)
            local src = H.absolute(url, Madara.img_from_attrs(attrs))
            if src and not seen[src] then
                seen[src] = true
                pages[#pages + 1] = { url = src, headers = { ["Referer"] = url } }
            end
        end
        -- Preferred: one image per div.page-break.
        local pos = 1
        while true do
            local s, e = region:find('<div class="page%-break', pos)
            if not s then break end
            local img_s, img_attrs, img_e = region:match("()<img([%s/][^>]*)>()", e)
            if not img_s then break end
            add(img_attrs)
            pos = img_e
        end
        if #pages == 0 then
            for attrs in H.tags(region, "img") do add(attrs) end
        end
        if #pages == 0 then
            if body:find("login-required", 1, true) then error(S.name .. " requires an account for this chapter.", 0) end
            error(S.name .. " returned no chapter images; the site may have changed.", 0)
        end
        return pages
    end

    -- Mihon (lib-multisrc/madara, lib 1.6): new entries store SManga.url = the
    -- WordPress post id (digits) with the path in memo {"path": "/manga/x/"};
    -- older entries keep the path ("/manga/x/"), which the extension still
    -- accepts. SChapter.url = the chapter slug with memo {"mangaPath": ...};
    -- older entries store the full chapter path. A post id with no memo cannot
    -- be mapped offline (it needs /?p=<id>), so manga_id returns nil then.
    local aliases = (o.mihon and o.mihon.dir_aliases) or {}
    local function manga_path(path)
        if type(path) ~= "string" then return nil end
        path = Mi.bare(path)
        if not path then return nil end
        local dir, slug = path:match("^/([^/]+)/([^/]+)/?$")
        if not dir then return nil end
        if aliases[dir] then dir = DIR end
        local id = "/" .. dir .. "/" .. slug .. "/"
        return id:match("^/[%w%-%._~%%/]+/$") and not id:find("..", 1, true) and id or nil
    end
    local function series_of(chapter_id) return chapter_id:match("^(/[^/]+/[^/]+/)[^/]+/$") end
    S.mihon = Mi.new(Mi.merge({
        name = o.name, lang = S.lang,
        manga_id = function(url, ctx)
            if url:match("^%d+$") then return manga_path(Mi.memo(ctx, "path")) end
            return manga_path(url)
        end,
        manga_url = function(id) return id end,
        manga_memo = function(id) return Mi.json({ path = id }) end,
        chapter_id = function(url, ctx)
            local id
            if url:find("/", 1, true) then
                local path = Mi.bare(url)
                id = path and (path:match("/$") and path or path .. "/")
            else
                local series = manga_path(Mi.memo(ctx, "mangaPath")) or manga_path(ctx.manga_id)
                id = series and url:match("^[%w%-%._~%%]+$") and (series .. url .. "/")
            end
            return id and series_of(id) and not id:find("..", 1, true) and id or nil
        end,
        -- mihon: unverified for libraries still on the pre-1.6 path spelling
        chapter_url = function(id) return (id:match("([^/]+)/?$")) end,
        chapter_memo = function(id, _, ctx)
            local series = (ctx and manga_path(ctx.manga_id)) or series_of(id)
            return series and Mi.json({ mangaPath = series }) or nil
        end,
        chapter_manga = series_of,
    }, o.mihon))
    S.mihon.dir_aliases = nil

    return S
end

return Madara
