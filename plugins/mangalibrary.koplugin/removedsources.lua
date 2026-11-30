-- Sources KomaHon used to ship as Lua code (MangaDex, WeebCentral and the
-- catalog). They are gone: every source now is a Mihon extension on a
-- Suwayomi server. Libraries still hold manga from them, so this file keeps
-- what those entries need:
--   * the name to show ("WeebCentral"), and
--   * the mapping between their ids and Mihon's (source id, urls), so a
--     Mihon backup or a SyncYomi sync carries them unchanged and finds them
--     again (see mihonmap.lua).
-- Nothing here can load a manga. Such an entry keeps its read state and its
-- downloaded chapters, and is moved to a Suwayomi source with Migrate.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Mi = dofile(HERE .. "mihonmap.lua")

local R = {}
R.list = {}
R.by_id = {}

local function add(id, name, lang, base_url, mihon, nsfw)
    local s = { id = id, name = name, lang = lang, base_url = base_url, mihon = mihon, nsfw = nsfw == true,
        removed = true }
    R.list[#R.list + 1] = s
    R.by_id[id] = s
    return s
end

-- MangaDex (src/all/mangadex): one Mihon source per language, name
-- "MangaDex", SManga.url = "/manga/<uuid>", SChapter.url = "/chapter/<uuid>".
local function mangadex(id, name, lang)
    add(id, name, lang, "https://mangadex.org", Mi.simple({ name = "MangaDex", lang = lang,
        mpat = "/manga/(%x+%-%x+%-%x+%-%x+%-%x+)/?", mprefix = "/manga/",
        cpat = "/chapter/(%x+%-%x+%-%x+%-%x+%-%x+)/?", cprefix = "/chapter/" }))
end
mangadex("mangadex", "MangaDex", "en")
mangadex("mangadex_de", "MangaDex (Deutsch)", "de")
mangadex("mangadex_es", "MangaDex (Español)", "es")
mangadex("mangadex_es_la", "MangaDex (Español, Latinoamérica)", "es-419")
mangadex("mangadex_fr", "MangaDex (Français)", "fr")
mangadex("mangadex_it", "MangaDex (Italiano)", "it")
mangadex("mangadex_pt_br", "MangaDex (Português, Brasil)", "pt-BR")

-- Weeb Central (src/en/weebcentral): SManga.url = "/series/<id>/<title-slug>",
-- SChapter.url = "/chapters/<id>". Our ids drop the title slug; new urls keep
-- it when the stored web url has one, else "/series/<id>" (the extension only
-- reads the id segment).
do
    local function series_id(url) return Mi.bare(url):match("^/series/([%w_%-]+)") end
    add("weebcentral", "WeebCentral", "en", "https://weebcentral.com", Mi.new({
        name = "Weeb Central", lang = "en",
        manga_id = series_id,
        manga_url = function(id, manga)
            local p = Mi.bare(manga.url)
            if p and series_id(p) == id then return p end
            return "/series/" .. id
        end,
        chapter_id = function(url) return Mi.bare(url):match("^/chapters/([%w_%-]+)/?$") end,
        chapter_url = function(id) return "/chapters/" .. id end,
    }))
end

-- Madara (lib-multisrc/madara, lib 1.6): new entries store SManga.url = the
-- WordPress post id (digits) with the path in memo {"path": "/manga/x/"};
-- older entries keep the path ("/manga/x/"), which the extension still
-- accepts. SChapter.url = the chapter slug with memo {"mangaPath": ...};
-- older entries store the full chapter path. A post id with no memo cannot
-- be mapped offline (it needs /?p=<id>), so manga_id returns nil then.
-- o = { dir = the site's manga directory, aliases = { old_dir = true }, id=, version_id= }
local function madara(id, name, base_url, o, nsfw)
    o = o or {}
    local DIR = o.dir or "manga"
    local aliases = o.aliases or {}
    local function manga_path(path)
        if type(path) ~= "string" then return nil end
        path = Mi.bare(path)
        if not path then return nil end
        local dir, slug = path:match("^/([^/]+)/([^/]+)/?$")
        if not dir then return nil end
        if aliases[dir] then dir = DIR end
        local mid = "/" .. dir .. "/" .. slug .. "/"
        return mid:match("^/[%w%-%._~%%/]+/$") and not mid:find("..", 1, true) and mid or nil
    end
    local function series_of(chapter_id) return chapter_id:match("^(/[^/]+/[^/]+/)[^/]+/$") end
    add(id, name, "en", base_url, Mi.new({
        name = o.name or name, lang = "en", id = o.id, version_id = o.version_id,
        manga_id = function(url, ctx)
            if url:match("^%d+$") then return manga_path(Mi.memo(ctx, "path")) end
            return manga_path(url)
        end,
        manga_url = function(mid) return mid end,
        manga_memo = function(mid) return Mi.json({ path = mid }) end,
        chapter_id = function(url, ctx)
            local cid
            if url:find("/", 1, true) then
                local path = Mi.bare(url)
                cid = path and (path:match("/$") and path or path .. "/")
            else
                local series = manga_path(Mi.memo(ctx, "mangaPath")) or manga_path(ctx.manga_id)
                cid = series and url:match("^[%w%-%._~%%]+$") and (series .. url .. "/")
            end
            return cid and series_of(cid) and not cid:find("..", 1, true) and cid or nil
        end,
        chapter_url = function(cid) return (cid:match("([^/]+)/?$")) end,
        chapter_memo = function(cid, _, ctx)
            local series = (ctx and manga_path(ctx.manga_id)) or series_of(cid)
            return series and Mi.json({ mangaPath = series }) or nil
        end,
        chapter_manga = series_of,
    }), nsfw)
end
madara("manhuaplus", "Manhua Plus", "https://manhuaplus.com")
madara("manhwatop", "Manhwatop", "https://manhwatop.com")
madara("mangaread", "MangaRead.org", "https://www.mangaread.org")
madara("mangasushi", "Mangasushi", "https://mangasushi.org")
madara("manhuahot", "ManhuaHot", "https://manhuahot.com")
madara("mangaowl", "MangaOwl.io (unoriginal)", "https://mangaowl.io", { dir = "read-1" })
madara("toonily", "Toonily", "https://toonily.com", { dir = "serie", aliases = { webtoon = true } }, true)

-- MangaThemesia (lib-multisrc/mangathemesia): SManga.url = "<dir>/<slug>/"
-- and SChapter.url = "/<chapter-slug>/" (setUrlWithoutDomain). Locked
-- chapters are stored as "#locked-<id>" or "/?p=<id>"; they have no id here.
-- Older entries may use another directory (sites move /manga/ <-> /series/),
-- so any single directory is accepted.
local function themesia(id, name, base_url, dir, o)
    o = o or {}
    add(id, name, "en", base_url, Mi.new({
        name = name, lang = "en", id = o.id, version_id = o.version_id,
        manga_id = function(url)
            local slug = Mi.bare(url):match("^/[^/]+/([^/]+)/?$")
            return slug and slug:match("^[%w%-_.%%]+$")
        end,
        manga_url = function(mid) return dir .. "/" .. mid .. "/" end,
        chapter_id = function(url)
            local path = Mi.path(url)
            if path:find("[?#]") then return nil end
            local cid = path:gsub("^/", ""):gsub("/$", "")
            return cid:match("^[%w%-_.%%/]+$")
        end,
        chapter_url = function(cid) return "/" .. cid .. "/" end,
    }))
end
themesia("arenascans", "Arena Scans", "https://arenascan.com", "/manga")
themesia("asterscans", "Aster Scans", "https://asterscans.com", "/manga")
themesia("evascans", "Eva Scans", "https://evascans.net", "/series")
themesia("kingofshojo", "King of Shojo", "https://kingofshojo.com", "/manga")
themesia("lagoonscans", "Lagoon Scans", "https://lagoonscans.com", "/manga")
themesia("madarascans", "Madara Scans", "https://madarascans.net", "/series")
themesia("rackus", "Rackus", "https://rackusreads.com", "/manga", { version_id = 3 })
themesia("thunderscans", "Thunder Scans", "https://en-thunderscans.com", "/comics")
themesia("violetscans", "Violet Scans", "https://violetmanga.com", "/comics", { id = "9079184529211162476" })

-- MangaBox (lib-multisrc/mangabox): SManga.url = "/manga/<slug>" with memo
-- {"slug": ...} (memo wins; legacy entries may hold a full URL).
-- SChapter.url = the full chapter URL on the mirror chosen in Mihon,
-- "https://<mirror>/manga/<slug>/<chapter>"; any host is accepted here and
-- new urls use the extension's default mirror (chapter_base).
local function mangabox(id, name, base_url, chapter_base, o)
    o = o or {}
    local function valid_slug(v) return type(v) == "string" and v:match("^[%w%-_.]+$") or nil end
    local function title_slug(title)
        if type(title) ~= "string" then return nil end
        local t = title:lower():gsub("[^a-z0-9%s%-]", ""):gsub("^%s+", ""):gsub("%s+$", "")
        t = t:gsub("[%s%-]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
        return t ~= "" and t or nil
    end
    add(id, name, "en", base_url, Mi.new({
        name = name, lang = "en", id = o.id,
        manga_id = function(url, ctx)
            local slug = valid_slug(Mi.memo(ctx, "slug"))
            if slug then return slug end
            local path = Mi.bare(url)
            slug = valid_slug(path:match("^/manga/([^/]+)/?$"))
            if slug and o.title_slug and slug:match("^%l%l%d+$") then slug = title_slug(ctx.title) end
            return slug
        end,
        manga_url = function(mid) return "/manga/" .. mid end,
        manga_memo = function(mid) return Mi.json({ slug = mid }) end,
        chapter_id = function(url)
            local a, b = Mi.bare(url):match("^/manga/([^/]+)/([^/]+)/?$")
            return valid_slug(a) and valid_slug(b) and (a .. "/" .. b) or nil
        end,
        chapter_url = function(cid) return chapter_base .. "/manga/" .. cid end,
    }))
end
mangabox("mangabat", "Mangabat", "https://www.mangabats.com", "https://www.mangabats.com")
mangabox("mangakakalot", "Mangakakalot", "https://www.mangagoku.com", "https://www.katamanga.com", { title_slug = true })
mangabox("manganato", "Manganato", "https://www.manganato.gg", "https://www.saiyanmanga.com", { id = "1024627298672457456" })

-- MangaHere / MangaFox (src/en/mangahere, src/en/mangafox):
-- setUrlWithoutDomain, so SManga.url = "/manga/<slug>/", SChapter.url =
-- "/manga/<slug>/[vNN/]cNNN/1.html".
local function fox(id, name, base_url, mihon_name, mihon_id)
    add(id, name, "en", base_url, Mi.new({
        name = mihon_name, lang = "en", id = mihon_id,
        manga_id = function(url) return Mi.bare(url):match("^/manga/([%w_%-]+)/?$") end,
        manga_url = function(mid) return "/manga/" .. mid .. "/" end,
        chapter_id = function(url)
            local p = Mi.bare(url):match("^/manga/([%w_%-]+/[%w_%./%-]+%.html)$")
            return p and not p:find("..", 1, true) and p or nil
        end,
        chapter_url = function(cid) return "/manga/" .. cid end,
    }))
end
fox("mangafox", "MangaFox (FanFox)", "https://fanfox.net", "MangaFox")
fox("mangahere", "MangaHere", "https://www.mangahere.cc", "Mangahere", "2")

-- Asura Scans (src/en/asurascans): SManga.url = "/series/<api slug>" with
-- memo {"slug": <public slug, may carry a random "-xxxxxxxx" suffix>};
-- SChapter.url = "/series/<api slug>/chapter/<number>" with memo
-- {"mangaSlug": ...}. Mihon asks to refresh the chapter list when a chapter
-- memo is missing, so chapter_memo is not provided.
add("asurascans", "Asura Scans", "en", "https://asurascans.com", Mi.new({
    name = "Asura Scans", lang = "en",
    manga_id = function(url) return Mi.bare(url):match("^/series/([%w%-_.]+)/?$") end,
    manga_url = function(id) return "/series/" .. id end,
    manga_memo = function(id, manga)
        local public = Mi.bare(manga and manga.url or "")
        return Mi.json({ slug = public and public:match("^/comics/([%w%-_.]+)") or id })
    end,
    chapter_id = function(url)
        local slug, num = Mi.bare(url):match("^/series/([%w%-_.]+)/chapter/([%d.]+)/?$")
        return slug and (slug .. "/" .. num) or nil
    end,
    chapter_url = function(id)
        local slug, num = id:match("^(.+)/([^/]+)$")
        return "/series/" .. slug .. "/chapter/" .. num
    end,
}))

-- Comizy (src/en/comizy, lib-multisrc/mangak): the API's relative urls,
-- "/<slug>" and "/<slug>/<chapter>". Entries migrated from MangaBuddy keep an
-- "#<id>" suffix on the manga url.
add("comizy", "Comizy (MangaBuddy)", "en", "https://comizy.io", Mi.simple({ name = "Comizy", lang = "en",
    mpat = "/([%w%-_.]+)/?", mprefix = "/",
    cpat = "/([%w%-_.]+/[%w%-_.]+)/?", cprefix = "/" }), true)

-- Flame Comics (src/en/flamecomics, id overridden in build.gradle.kts):
-- SManga.url = "/series/<id>", SChapter.url = "/series/<id>/<token>".
add("flamecomics", "Flame Comics", "en", "https://flamecomics.xyz", Mi.simple({ name = "Flame Comics", lang = "en",
    id = "8531542650987673943",
    mpat = "/series/(%d+)/?", mprefix = "/series/",
    cpat = "/series/(%d+/[%w]+)/?", cprefix = "/series/" }))

-- MangaKatana (src/en/mangakatana): SManga.url = "/manga/<slug>.<n>",
-- SChapter.url = "/manga/<slug>.<n>/c<k>".
add("mangakatana", "MangaKatana", "en", "https://mangakatana.com", Mi.simple({ name = "MangaKatana", lang = "en",
    mpat = "/manga/([%w%-_.]+%.%d+)/?", mprefix = "/manga/",
    cpat = "/manga/([%w%-_.]+%.%d+/[%w%-_.]+)/?", cprefix = "/manga/" }))

-- MangaPill (src/en/mangapill): SManga.url = "/manga/<n>/<slug>",
-- SChapter.url = "/chapters/<n-m>/<slug>".
add("mangapill", "MangaPill", "en", "https://mangapill.com", Mi.simple({ name = "MangaPill", lang = "en",
    mpat = "/manga/(%d+/[%w%-_.]+)/?", mprefix = "/manga/",
    cpat = "/chapters/([%w%-]+/[%w%-_.]+)/?", cprefix = "/chapters/" }))

-- MangaTown (src/en/mangatown): SManga.url = "/manga/<slug>/",
-- SChapter.url = "/manga/<slug>/[vNN/]cNNN/".
add("mangatown", "MangaTown", "en", "https://www.mangatown.com", Mi.new({
    name = "Mangatown", lang = "en",
    manga_id = function(url) return Mi.bare(url):match("^/manga/([%w_%-.]+)/?$") end,
    manga_url = function(id) return "/manga/" .. id .. "/" end,
    chapter_id = function(url)
        local p = Mi.bare(url):gsub("/$", "")
        local id = p:match("^/manga/([%w_%-.]+/[%w_%-.]+)$") or p:match("^/manga/([%w_%-.]+/[%w_%-.]+/[%w_%-.]+)$")
        return id and not id:find("..", 1, true) and id or nil
    end,
    chapter_url = function(id) return "/manga/" .. id .. "/" end,
}))

-- Webtoons (src/all/webtoons, source "Webtoons.com"): SManga.url = the series
-- path "/en/<genre>/<slug>/list?title_no=<n>", SChapter.url = the viewer link
-- "/en/.../viewer?title_no=<n>&episode_no=<k>". Both are our ids as they are.
-- Deep-linked entries ("/episodeList?titleNo=<n>") carry no genre/slug and
-- cannot be mapped offline.
do
    local function unescape(s) return (s:gsub("&amp;", "&")) end
    local function series_path(url)
        if not url then return nil end
        local path = url:match("^https://www%.webtoons%.com(/.+)$") or url:match("^https://m%.webtoons%.com(/.+)$") or url
        path = unescape(path)
        if path:match("^/[%w%-]+/[%w%-]+/[%w%-%%]+/list%?title_no=%d+$") then return path end
        return nil
    end
    add("webtoons", "WEBTOON (English)", "en", "https://www.webtoons.com", Mi.new({
        name = "Webtoons.com", lang = "en",
        manga_id = function(url) return series_path(Mi.path(url)) end,
        manga_url = function(id) return id end,
        chapter_id = function(url)
            local p = unescape(Mi.path(url))
            return p:match("^/[%w%-]+/[%w%-]+/[%w%-%%]+/[%w%-%%]+/viewer%?title_no=%d+&episode_no=%d+$")
        end,
        chapter_url = function(id) return id end,
    }))
end

--- The removed source with this id ({ id, name, lang, nsfw, base_url, mihon }), or nil.
function R.get(id) return R.by_id[id] end

--- Make backups and sync know them: Backup.registerSource for each.
function R.register(Backup)
    for _, s in ipairs(R.list) do Backup.registerSource(s) end
end

return R
