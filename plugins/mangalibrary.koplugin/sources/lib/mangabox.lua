-- MangaBox family (Mangakakalot / Manganato / Mangabat networks).
-- Native Lua adaptation of Keiyoushi's lib-multisrc/mangabox (Apache-2.0):
-- https://github.com/keiyoushi/extensions-source/tree/main/lib-multisrc/mangabox
--
-- Two layouts exist: "legacy" (manganato.gg, mangabats.com: list-comic-item-wrap
-- cards, manga-info-top details) and "modern" (mangagoku.com: Tailwind grid).
-- Both share the JSON chapter API /api/manga/<slug>/chapters?limit=-1 and the
-- same slugs and image CDN (img-r*.2xstorage.com, needs the site Referer).
--
-- Upstream retries failed images on the alternative CDNs listed in the chapter
-- page (cdns / backupImage). We expose those as `fallback_urls` on each page.
-- Legacy mirrors put /search/* behind a Cloudflare challenge; text search
-- falls back to `search_fallback` (a modern mirror of the same network) and
-- maps results back to the site's own host (slugs are shared).
--
-- Mangabox.new{ id=, name=, base_url=, legacy=bool, icon_url=, description=,
--               search_fallback=, nsfw=,
--               mihon = { name=, id=, chapter_base= (Keiyoushi default mirror),
--                         title_slug=bool (Mangakakalot legacy "ab123" slugs) } }
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local H = dofile(HERE .. "html.lua")
local C = dofile(HERE .. "common.lua")
local Mi = dofile(HERE .. "mihon.lua")

local M = { VERSION = 1 }

local GENRES = {
    { "All", "all" },
    { "4-Koma", "4-koma" }, { "Action", "action" }, { "Adaptation", "adaptation" }, { "Adult", "adult" },
    { "Adventure", "adventure" }, { "Age gap", "age-gap" }, { "Ai art", "ai-art" }, { "Aliens", "aliens" },
    { "Animals", "animals" }, { "Anthology", "anthology" }, { "Artbook", "artbook" },
    { "Avant garde", "avant-garde" }, { "Award winning", "award-winning" }, { "Beasts", "beasts" },
    { "Boys love", "boys-love" }, { "Blackmail", "blackmail" }, { "Bloody", "bloody" },
    { "Bodyswap", "bodyswap" }, { "Brocon/Siscon", "brocon-siscon" }, { "Cars", "cars" },
    { "Cartoon", "cartoon" }, { "Cheating infidelity", "cheating-infidelity" },
    { "Childhood friends", "childhood-friends" }, { "College life", "college-life" }, { "Comedy", "comedy" },
    { "Comic", "comic" }, { "Contest winning", "contest-winning" }, { "Cooking", "cooking" },
    { "Creators", "creators" }, { "Crime", "crime" }, { "Crossdressing", "crossdressing" },
    { "Cultivation", "cultivation" }, { "Death game", "death-game" }, { "Degeneratemc", "degeneratemc" },
    { "Delinquents", "delinquents" }, { "Dementia", "dementia" }, { "Demons", "demons" },
    { "Doujinshi", "doujinshi" }, { "Drama", "drama" }, { "Ecchi", "ecchi" }, { "Employee", "employee" },
    { "Erotica", "erotica" }, { "Fan colored", "fan-colored" }, { "Fantasy", "fantasy" },
    { "Female protagonists", "female-protagonists" }, { "Fetish", "fetish" }, { "Full color", "full-color" },
    { "Game", "game" }, { "Gender bender", "gender-bender" }, { "Genderswap", "genderswap" },
    { "Ghosts", "ghosts" }, { "Girls love", "girls-love" }, { "Gore", "gore" }, { "Gourmet", "gourmet" },
    { "Graphic novel", "graphic-novel" }, { "Gyaru", "gyaru" }, { "Harem", "harem" },
    { "Heartwarming", "heartwarming" }, { "Hentai", "hentai" }, { "Historical", "historical" },
    { "Horror", "horror" }, { "Imageset", "imageset" }, { "Incest", "incest" },
    { "Informative", "informative" }, { "Isekai", "isekai" }, { "Iyashikei", "iyashikei" },
    { "Josei", "josei" }, { "Kids", "kids" }, { "Korean", "korean" }, { "Liexing", "liexing" },
    { "Loli", "loli" }, { "Long strip", "long-strip" }, { "Mafia", "mafia" }, { "Magic", "magic" },
    { "Magical girls", "magical-girls" }, { "Mahou shoujo", "mahou-shoujo" },
    { "Male protagonists", "male-protagonists" }, { "Manga", "manga" }, { "Mangatoon", "mangatoon" },
    { "Manhua", "manhua" }, { "Manhwa", "manhwa" }, { "Martial arts", "martial-arts" },
    { "Master servant", "master-servant" }, { "Mature", "mature" }, { "Mecha", "mecha" },
    { "Medical", "medical" }, { "Military", "military" }, { "Monsters", "monsters" },
    { "Monster girls", "monster-girls" }, { "Murim", "murim" }, { "Music", "music" },
    { "Mystery", "mystery" }, { "Netorare", "netorare" }, { "Netori", "netori" }, { "Ninja", "ninja" },
    { "Non human", "non-human" }, { "Office", "office" }, { "Office workers", "office-workers" },
    { "Official colored", "official-colored" }, { "Old people", "old-people" },
    { "Omegaverse", "omegaverse" }, { "One shot", "one-shot" }, { "Others", "others" },
    { "Overpowered", "overpowered" }, { "Parody", "parody" }, { "Philosophical", "philosophical" },
    { "Ping ping jun", "ping-ping-jun" }, { "Police", "police" }, { "Pornographic", "pornographic" },
    { "Post apocalyptic", "post-apocalyptic" }, { "Psychological", "psychological" },
    { "Reincarnation", "reincarnation" }, { "Revenge", "revenge" }, { "Reverse", "reverse" },
    { "Reverse harem", "reverse-harem" }, { "Romance", "romance" }, { "Royal family", "royal-family" },
    { "Royalty", "royalty" }, { "Samurai", "samurai" }, { "School", "school" },
    { "School life", "school-life" }, { "Sci fi", "sci-fi" }, { "Science fiction", "science-fiction" },
    { "Seinen", "seinen" }, { "Self published", "self-published" }, { "Sexual violence", "sexual-violence" },
    { "Shota", "shota" }, { "Shoujo", "shoujo" }, { "Shoujo ai", "shoujo-ai" }, { "Shounen", "shounen" },
    { "Shounen ai", "shounen-ai" }, { "Showbiz", "showbiz" }, { "Slice of life", "slice-of-life" },
    { "Smut", "smut" }, { "Sm bdsm", "sm-bdsm" }, { "Soft yaoi", "soft-yaoi" }, { "Space", "space" },
    { "Sports", "sports" }, { "Spy", "spy" }, { "Step family", "step-family" },
    { "Super power", "super-power" }, { "Superhero", "superhero" }, { "Supernatural", "supernatural" },
    { "Survival", "survival" }, { "Suspense", "suspense" }, { "System", "system" },
    { "Teacher student", "teacher-student" }, { "Thriller", "thriller" }, { "Time travel", "time-travel" },
    { "Traditional games", "traditional-games" }, { "Tragedy", "tragedy" },
    { "Transmigration", "transmigration" }, { "Vampires", "vampires" }, { "Video games", "video-games" },
    { "Villainess", "villainess" }, { "Violence", "violence" }, { "Virtual reality", "virtual-reality" },
    { "Web comic", "web-comic" }, { "Webtoons", "webtoons" }, { "Western", "western" }, { "Wuxia", "wuxia" },
    { "Xianxia", "xianxia" }, { "Yaoi", "yaoi" }, { "Yuri", "yuri" }, { "Zombies", "zombies" },
}
M.GENRES = GENRES

local function valid_value(options, v)
    if type(v) ~= "string" then return nil end
    for _, o in ipairs(options) do if o[2] == v then return v end end
    return nil
end

local function slug_of(url)
    return url and url:match("/manga/([%w%-_.]+)") or nil
end

function M.new(o)
    local BASE = o.base_url
    local legacy = o.legacy and true or false
    local SORTS = legacy and { { "Top read", "topview" }, { "Latest", "latest" }, { "Newest", "newest" } }
        or { { "Top read", "views" }, { "Latest", "latest" }, { "Newest", "newest" }, { "A-Z", "az" },
            { "Most chapters", "chapters" }, { "Most followed", "follows" }, { "Top rated", "rating" } }
    local STATUSES = { { "All", "all" }, { "Completed", "completed" }, { "Ongoing", "ongoing" } }
    local FILTER_ID = { newest = { all = "1", completed = "2", ongoing = "3" },
        latest = { all = "4", completed = "5", ongoing = "6" }, topview = { all = "7", completed = "8", ongoing = "9" } }

    local S = {
        id = o.id, name = o.name, lang = o.lang or "en", version = M.VERSION + (o.version_offset or 0),
        nsfw = o.nsfw or false, base_url = BASE, supports_latest = true, icon_url = o.icon_url,
        description = o.description,
        filters = {
            { key = "sort", name = "Order by", type = "select", default = 1, options = SORTS },
            { key = "status", name = "Status", type = "select", default = 1, options = STATUSES },
            { key = "genre", name = "Category", type = "select", default = 1, options = GENRES },
        },
    }

    local function referer() return { ["Referer"] = BASE .. "/" } end

    local function document(http, url, name)
        return H.check(http:get(url, referer()), name or o.name)
    end

    -- Cards of either layout. `host` rewrites links to another mirror's base.
    local function cards(body, host)
        local items, seen = {}, {}
        local function add(slug, title, cover)
            if slug and title and title ~= "" and not seen[slug] then
                seen[slug] = true
                items[#items + 1] = { id = slug, title = title, url = (host or BASE) .. "/manga/" .. slug,
                    cover_url = H.absolute(BASE .. "/", cover), cover_headers = referer() }
            end
        end
        if body:find("list-comic-item-wrap", 1, true) or body:find("list-truyen-item-wrap", 1, true)
            or body:find("story_item", 1, true) then
            local starts = {}
            for pos in body:gmatch('()<div class="list%-%a+%-item%-wrap') do starts[#starts + 1] = pos end
            for pos in body:gmatch('()<div class="story_item') do starts[#starts + 1] = pos end
            table.sort(starts)
            for i, s in ipairs(starts) do
                local card = body:sub(s, (starts[i + 1] or #body + 1) - 1)
                local href, title = card:match('<h3[^>]*>%s*<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
                local img = card:match('<img[^>]-src="([^"]+)"')
                add(slug_of(href), title and H.clean(title), img)
            end
        else
            for card in body:gmatch('<div class="group relative flex flex%-col(.-)</h3>') do
                local href, title = card:match('<h3[^>]*>%s*<a[^>]-href="([^"]+)"[^>]*>(.-)</a>')
                local img = card:match('<img[^>]-src="([^"]+)"')
                add(slug_of(href), title and H.clean(title), img)
            end
        end
        return items
    end

    local function has_next(body, page)
        return body:find("page=" .. (page + 1) .. '"', 1, true) ~= nil
            or body:find("page=" .. (page + 1) .. "&", 1, true) ~= nil
    end

    local function listing(http, url, page, host)
        local body = document(http, url)
        return { items = cards(body, host), has_next = has_next(body, page) }
    end

    function S:popular(http, page)
        page = C.page(page)
        return listing(http, BASE .. "/manga-list/hot-manga?page=" .. page, page)
    end

    function S:latest(http, page)
        page = C.page(page)
        return listing(http, BASE .. "/manga-list/latest-manga?page=" .. page, page)
    end

    -- Mangakakalot's change_alias(): lowercase, strip accents, punctuation -> "_".
    local function normalize(q)
        q = q:lower()
        local map = { a = "[àáạảãâầấậẩẫăằắặẳẵ]", e = "[èéẹẻẽêềếệểễ]", i = "[ìíịỉĩ]",
            o = "[òóọỏõôồốộổỗơờớợởỡ]", u = "[ùúụủũưừứựửữ]", y = "[ỳýỵỷỹ]" }
        -- UTF-8 aware replacement: iterate characters.
        local out = {}
        for ch in q:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            local r = ch
            if #ch > 1 then
                if ch == "đ" then r = "d" end
                for letter, set in pairs(map) do
                    if set:find(ch, 1, true) then r = letter end
                end
            end
            out[#out + 1] = r
        end
        q = table.concat(out)
        q = q:gsub("[!@%%%^%*%(%)%+=<>%?/,%.:;'\" &#%[%]~%-_$]", "_"):gsub("_+", "_"):gsub("^_+", ""):gsub("_+$", "")
        return q
    end
    S.normalize = normalize

    local function modern_search_url(base, query, page)
        return base .. "/search?q=" .. H.encode_form(H.trim(query)) .. "&page=" .. page
    end

    function S:search(http, query, page, filters)
        page = C.page(page)
        query = H.trim(query or "")
        filters = filters or {}
        if query ~= "" then
            if not legacy then return listing(http, modern_search_url(BASE, query, page), page) end
            local ok, res = pcall(listing, http, BASE .. "/search/story/" .. H.encode(normalize(query))
                .. "?page=" .. page, page)
            if ok then return res end
            if not o.search_fallback then error(res, 0) end
            -- Same network, same slugs: search on the modern mirror, keep our host.
            local body = H.check(http:get(modern_search_url(o.search_fallback, query, page),
                { ["Referer"] = o.search_fallback .. "/" }), o.name)
            return { items = cards(body, BASE), has_next = has_next(body, page) }
        end
        local sort = valid_value(SORTS, filters.sort)
        local status = valid_value(STATUSES, filters.status) or "all"
        local genre = valid_value(GENRES, filters.genre) or "all"
        if legacy then
            if not sort and status == "all" and genre == "all" then return self:popular(http, page) end
            local id = FILTER_ID[sort or "topview"][status]
            return listing(http, BASE .. "/genre/" .. genre .. "?filter=" .. id .. "&page=" .. page, page)
        end
        if status == "all" and genre == "all" and (sort == nil or sort == "latest") then
            if sort == "latest" then return self:latest(http, page) end
            return self:popular(http, page)
        end
        local url = BASE .. "/search?"
        if status ~= "all" then url = url .. "status=" .. status .. "&" end
        if genre ~= "all" then url = url .. "genres=" .. genre .. "&" end
        if sort then url = url .. "sort=" .. sort .. "&" end
        return listing(http, url .. "page=" .. page, page)
    end

    local function check_slug(manga)
        local slug = manga.id or slug_of(manga.url)
        assert(type(slug) == "string" and slug:match("^[%w%-_.]+$"), "Invalid " .. o.name .. " manga id")
        return slug
    end

    function S:details(http, manga)
        local slug = check_slug(manga)
        local url = BASE .. "/manga/" .. slug
        local body = document(http, url)
        if body:sub(1, 300):find("REDIRECT :", 1, true) then error(o.name .. ": source URL has changed", 0) end
        body = H.prepare(body)
        local d = { url = url, genres = {} }
        if body:find('class="manga-info-top"', 1, true) then
            local info = H.slice(body, 'class="manga-info-top"', 'id="contentBox"')
            d.title = info:match("<h1[^>]*>(.-)</h1>")
            local author = info:match("<li>%s*Author%(s%)%s*:(.-)</li>")
            d.author = author and H.clean(author)
            d.status = C.status(info:match("<li>%s*Status%s*:(.-)</li>"))
            local genres = info:match('<li class="genres">(.-)</li>') or ""
            for g in genres:gmatch("<a[^>]*>(.-)</a>") do C.add_unique(d.genres, H.clean(g)) end
            d.cover_url = info:match('class="manga%-info%-pic">%s*<img[^>]-src="([^"]+)"')
            local desc = body:match('<div id="contentBox"[^>]*>(.-)</div>')
            if desc then
                desc = desc:gsub("<h2.-</h2>", "")
                d.description = H.clean(desc, true)
            end
        else
            local info = H.slice(body, "<h1", "You may also")
            d.title = info:match("<h1[^>]*>(.-)</h1>")
            local function field(label)
                local v = body:match(">" .. label .. "</span>%s*<span[^>]*>(.-)</span></div>")
                return v and H.clean(v) or nil
            end
            d.author = field("Authors") or field("Author")
            d.status = C.status(field("Status"))
            for g in info:gmatch('<a[^>]-href="/genre/[^"]*"[^>]*>(.-)</a>') do C.add_unique(d.genres, H.clean(g)) end
            local desc = info:match('<div class="prose%-summary[^"]*">(.-)</div>')
            d.description = desc and H.clean(desc, true) or nil
            local top = H.slice(body, '<div class="relative overflow-hidden', "<h1")
            d.cover_url = top:match('<img[^>]-src="(https?://[^"]+)"') or body:match('<meta property="og:image" content="([^"]+)"')
        end
        d.title = d.title and H.clean(d.title) or manga.title
        if d.author == "" then d.author = nil end
        if d.description == "" then d.description = nil end
        d.cover_url = d.cover_url and H.absolute(BASE .. "/", d.cover_url) or manga.cover_url
        return d
    end

    function S:chapters(http, manga)
        local slug = check_slug(manga)
        local raw = http:get(BASE .. "/api/manga/" .. slug .. "/chapters?limit=-1",
            { ["Referer"] = BASE .. "/manga/" .. slug, ["X-Requested-With"] = "XMLHttpRequest",
              ["Accept"] = "application/json" })
        H.check(raw, o.name)
        local data = require("dkjson").decode(raw)
        if type(data) ~= "table" or not data.success then return {} end
        local chapters, seen = {}, {}
        for _, c in ipairs(type(data.data) == "table" and data.data.chapters or {}) do
            local cslug, name = c.chapter_slug, c.chapter_name
            if type(cslug) == "string" and cslug:match("^[%w%-_.]+$") and type(name) == "string"
                and not seen[cslug] then
                seen[cslug] = true
                chapters[#chapters + 1] = {
                    id = slug .. "/" .. cslug, title = H.trim(H.decode(name)),
                    url = BASE .. "/manga/" .. slug .. "/" .. cslug,
                    number = tonumber(c.chapter_num) or C.chapter_number(name),
                    date_upload = type(c.updated_at) == "string" and C.date(c.updated_at) or nil,
                }
            end
        end
        return chapters
    end

    local function js_array(body, name)
        local inner = body:match(name .. "%s*=%s*%[([^%]]*)%]")
        local out = {}
        if not inner then return out end
        for item in inner:gmatch('"(.-)"') do
            item = item:gsub("\\/", "/"):gsub("/+$", "")
            if item ~= "" then out[#out + 1] = item end
        end
        return out
    end

    function S:pages(http, chapter)
        local id = chapter.id or (chapter.url or ""):match("/manga/([%w%-_.]+/[%w%-_.]+)")
        assert(type(id) == "string" and id:match("^[%w%-_.]+/[%w%-_.]+$"), "Invalid " .. o.name .. " chapter id")
        local url = BASE .. "/manga/" .. id
        local body = document(http, url)
        local headers = { ["Referer"] = BASE .. "/" }
        local pages = {}
        if not body:find("data-page=", 1, true) then
            local cdns = js_array(body, "cdns")
            for _, b in ipairs(js_array(body, "backupImage")) do cdns[#cdns + 1] = b end
            local images = js_array(body, "chapterImages")
            local bases = {}
            for _, c in ipairs(cdns) do
                local b = c:match("^(https://[^/]+)")
                if b then bases[#bases + 1] = b end
            end
            if #images > 0 and #bases > 0 then
                for _, path in ipairs(images) do
                    path = "/" .. path:gsub("^/+", "")
                    local fallback = {}
                    for i = 2, #bases do fallback[#fallback + 1] = bases[i] .. path end
                    pages[#pages + 1] = { url = bases[1] .. path, headers = headers,
                        fallback_urls = #fallback > 0 and fallback or nil }
                end
            else
                local reader = H.slice(body, 'class="container-chapter-reader"', "</div>")
                for attrs in H.tags(reader, "img") do
                    local src = H.absolute(url, H.attr_of(attrs, "src"))
                    if src then pages[#pages + 1] = { url = src, headers = headers } end
                end
            end
        else
            local pos = 1
            while true do
                local s, e = body:find('<div data%-page="%d+"[^>]*>', pos)
                if not s then break end
                pos = e + 1
                local close = body:find("</div>", e, true) or #body
                local src = body:sub(e + 1, close):match('<img[^>]-src="([^"]+)"')
                src = src and H.absolute(url, src)
                if src then pages[#pages + 1] = { url = src, headers = headers } end
            end
        end
        if #pages == 0 then error(o.name .. " returned no chapter images; the site may have changed.", 0) end
        return pages
    end

    -- Mihon (lib-multisrc/mangabox): SManga.url = "/manga/<slug>" with memo
    -- {"slug": ...} (memo wins; legacy entries may hold a full URL).
    -- SChapter.url = the full chapter URL on the mirror chosen in Mihon,
    -- "https://<mirror>/manga/<slug>/<chapter>"; any host is accepted here and
    -- new urls use the extension's default mirror (mihon.chapter_base).
    local mo = o.mihon or {}
    local CHAPTER_BASE = mo.chapter_base or BASE
    local function valid_slug(v) return type(v) == "string" and v:match("^[%w%-_.]+$") or nil end
    local function title_slug(title)
        if type(title) ~= "string" then return nil end
        local t = title:lower():gsub("[^a-z0-9%s%-]", ""):gsub("^%s+", ""):gsub("%s+$", "")
        t = t:gsub("[%s%-]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
        return t ~= "" and t or nil
    end
    S.mihon = Mi.new(Mi.merge({
        name = o.name, lang = S.lang,
        manga_id = function(url, ctx)
            local slug = valid_slug(Mi.memo(ctx, "slug"))
            if slug then return slug end
            local path = Mi.bare(url)
            slug = valid_slug(path:match("^/manga/([^/]+)/?$"))
            if slug and mo.title_slug and slug:match("^%l%l%d+$") then slug = title_slug(ctx.title) end
            return slug
        end,
        manga_url = function(id) return "/manga/" .. id end,
        manga_memo = function(id) return Mi.json({ slug = id }) end,
        chapter_id = function(url)
            local a, b = Mi.bare(url):match("^/manga/([^/]+)/([^/]+)/?$")
            return valid_slug(a) and valid_slug(b) and (a .. "/" .. b) or nil
        end,
        -- mihon: unverified for users on a non-default mirror (url host differs)
        chapter_url = function(id) return CHAPTER_BASE .. "/manga/" .. id end,
    }, mo))
    S.mihon.chapter_base, S.mihon.title_slug = nil, nil

    return S
end

return M
