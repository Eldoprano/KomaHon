-- Library manga whose source is missing, and the download fixes of the
-- device test of build cc4786c68 (run via run.py, no network):
--   * the server's whole extension list is cached in its own file, read
--     after a restart, and loaded on demand (Extensions tab, "Get source");
--   * a numeric Suwayomi source id gets a name from that list;
--   * "Get source" right on the manga page: one tap installs the extension
--     and the manga works again (a source KomaHon once had built in moves to
--     the extension that replaced it, with everything read and downloaded);
--   * a chapter the server does not know yet: its chapter list is read and
--     the download tried once more;
--   * download menu (Next 1/5/10/25, All unread, Delete read), no sort arrow;
--   * deleting downloads counts files, and drops every record of a file;
--   * a chapter not downloaded, offline: "No internet" at once.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "source-fix")
local app, check, strings, tap = H.app, H.check, H.strings, H.tap
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
local Backup = dofile(app.HERE .. "backup.lua")
local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
local json = require("dkjson")

local toasts, messages, confirms, menus = {}, {}, {}, {}
app.toast = function(_, t) toasts[#toasts + 1] = tostring(t) end
app.message = function(_, t) messages[#messages + 1] = tostring(t) end
local working, working_open = {}, 0
app.working = function(_, t)
    working[#working + 1] = tostring(t); working_open = working_open + 1
    return function() working_open = working_open - 1 end
end
app.confirm = function(_, text, ok, fn, cancel) confirms[#confirms + 1] = { text = text, ok = ok, fn = fn, cancel = cancel } end
app.menu = function(_, title, items) menus[#menus + 1] = { title = title, items = items } end
local online = false
app.isOnline = function() return online end
app.downloadDir = function() return H.tmp .. "/downloads" end
os.execute("mkdir -p " .. H.tmp .. "/books")
local function touch(path)
    local f = assert(io.open(path, "wb")); f:write("PK fake cbz"); f:close()
end
local function has_icon(screen, name)
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and tostring(op.widget.file or ""):find("/" .. name .. ".svg", 1, true) then return op end
    end
end

-- ===================================================== the extension list
local Ext = app.extensions
Ext.cache_path = H.tmp .. "/extensions.bin"
local ALL_KEY = "mangalibrary.suwayomi_extensions_all"
package.loaded[ALL_KEY] = nil
local WEEB_ID = "2131019126180322627"
local DEX_ES = Backup.sourceId("MangaDex", "es", 1)
local FULL = {
    { pkgName = "eu.kanade.tachiyomi.extension.en.weebcentral", name = "Weeb Central", lang = "en", version = "1.4" },
    { pkgName = "eu.kanade.tachiyomi.extension.all.mangadex", name = "MangaDex", lang = "all", version = "1.4" },
    { pkgName = "eu.kanade.tachiyomi.extension.en.comick", name = "Comick", lang = "en", installed = true },
}
local loads = 0
Ext.loadList = function(self, cb)
    loads = loads + 1
    local copy = {}
    for i, e in ipairs(FULL) do copy[i] = {}; for k, v in pairs(e) do copy[i][k] = v end end
    self:storeSuwayomiExtensions(copy)
    self:invalidate()
    if cb then cb(nil) end
end

check(not Ext:hasFullList(), "fresh settings: only the installed extensions are known")
local answer
Ext:ensureList(function(err) answer = err end)
check(answer == "offline" and loads == 0, "offline: the list is not loaded behind the reader's back")
online = true
Ext:ensureList(function(err, loaded) answer = { err, loaded } end)
check(loads == 1 and answer[1] == nil and answer[2] == true and Ext:hasFullList(), "online: loaded on demand")
Ext:ensureList(function(_, loaded) answer = loaded end)
check(loads == 1 and answer == false, "then known: not loaded again")
check(lfs.attributes(Ext.cache_path, "mode") == "file", "the whole list has its own cache file")
local slim = app.settings:readSetting("suwayomi_extensions")
check(#slim == 1 and slim[1].name == "Comick", "the settings keep only the installed one")
-- A restart: the list comes back from the file, offline.
online = false
package.loaded[ALL_KEY] = nil
Ext._cache_read = nil
check(Ext:hasFullList() and #Ext:suwayomiExtensions() == 3, "after a restart the whole list is there (offline)")
local by_name = {}
for _, row in ipairs(Ext:list()) do by_name[row.name] = row end
check(by_name.Comick.installed and not by_name["Weeb Central"].installed, "installed state from the settings")
-- A file that the settings do not name (other settings, a reset) is not used.
package.loaded[ALL_KEY] = nil
Ext._cache_read = nil
app.settings:saveSetting("suwayomi_extensions_cache", "something else")
check(not Ext:hasFullList(), "a cache file of other settings is ignored")
online = true
Ext:ensureList()
check(loads == 2 and Ext:hasFullList(), "…and read again from the server")

-- ===================================================== source names by id
local found = Ext:nameForId(DEX_ES)
check(found and found.name == "MangaDex" and found.lang == "es", "a numeric source id is named from the list")
check(Ext:nameForId(WEEB_ID).name == "Weeb Central", "single-language extension too")
check(Ext:nameForId("7537715367149829912") == nil, "an id no extension gives: unknown")
check(app:sourceName("suwayomi:" .. DEX_ES) == "MangaDex (not installed)", "sourceName uses it")
check(app:sourceName("suwayomi:7537715367149829912", true) == "Source 9912", "no raw id on screen")

-- ===================================================== a Suwayomi source not installed
local function add(source, id, title, chapters, extra)
    local e = app:entry(source, { id = id, title = title }, true)
    e.chapters = chapters
    for k, v in pairs(extra or {}) do e[k] = v end
    app:setFavorite(e, true)
    return e
end
local dex = add("suwayomi:" .. DEX_ES, "/manga/abc", "Dex En Español",
    { { id = "/chapter/2", number = 2, title = "Capítulo 2" }, { id = "/chapter/1", number = 1, title = "Capítulo 1" } })
check(dex.source_name == nil, "nothing stored for a source that is not installed")
local installs = {}
Ext.install = function(_, row, cb)
    installs[#installs + 1] = row.name
    row.installed = true
    if row.name == "MangaDex" then
        app:registerSource(Fake.new("suwayomi:" .. DEX_ES, "MangaDex"), "test")
    elseif row.name == "Weeb Central" then
        local src = Fake.new("suwayomi:" .. WEEB_ID, "Weeb Central")
        function src:search()
            return { items = { { id = "/series/OTHER/other", title = "Other" },
                { id = "/series/01J76XY7E9/weeb-manga", title = "Weeb Manga" } } }
        end
        function src:chapters()
            return { { id = "/chapters/CH03", number = 3, title = "Chapter 3" },
                { id = "/chapters/CH02", number = 2, title = "Chapter 2" },
                { id = "/chapters/CH01", number = 1, title = "Chapter 1" } }
        end
        app:registerSource(src, "test")
    end
    cb()
end
app:showTab("library")
app:open("manga", { entry = dex })
local m = app:top()
m:refresh()
local text = strings(m)
check(text:find("Source not installed", 1, true) and text:find("On the server: MangaDex", 1, true)
    and text:find("Install source", 1, true) and not text:find("Source not available", 1, true),
    "manga page: Source not installed, what the server has, Install source")
check(text:find("MangaDex", 1, true) and not text:find(DEX_ES, 1, true), "the source's name is shown, not its id")
tap(m, "Install source")
check(installs[1] == "MangaDex" and app.sources[dex.source], "one tap installs it: the manga's source works")
check(working[1] == "Installing MangaDex…" and working_open == 0, "a message shows during the install and is closed after")
check(toasts[#toasts] == "Installed MangaDex", "then Installed <name>")
check(app:top() == m and m.entry == dex, "still on the manga page")
m:refresh()
check(not strings(m):find("Install source", 1, true) and not strings(m):find("Source not installed", 1, true),
    "the banner is gone")
check(dex.source_name == "MangaDex", "its source's name is stored now")
app:pop()

-- ===================================================== a source KomaHon had built in
os.execute("mkdir -p " .. H.tmp .. "/books")
touch(H.tmp .. "/books/wc1.cbz")
local wc = add("weebcentral", "01J76XY7E9", "Weeb Manga",
    { { id = "CH02", number = 2, title = "Chapter 2" }, { id = "CH01", number = 1, title = "Chapter 1" } },
    { read = { CH01 = true }, last_page = { CH02 = 7 }, categories = { "Reading" },
      downloads = { CH01 = { path = H.tmp .. "/books/wc1.cbz", title = "Chapter 1", number = 1 } },
      history = { chapter_id = "CH02", time = 1700000000, page = 7 }, viewer = "rtl" })
wc.manga.url = "https://weebcentral.com/series/01J76XY7E9/Weeb-Manga"
-- The same manga twice in the library (once under Mihon's url).
local twin = add("weebcentral", "/series/01J76XY7E9/Weeb-Manga", "Weeb Manga",
    { { id = "CH02", number = 2, title = "Chapter 2" } }, { read = { CH02 = true } })
check(app:sourceGone(wc) and #app:goneTwins(wc) == 1, "a removed source, its manga twice")
-- Its list not known yet: the page still offers Get source (the tap reads it).
package.loaded[ALL_KEY] = nil
Ext._cache_read = nil
app.settings:delSetting("suwayomi_extensions_cache")
online = false
check(not Ext:hasFullList(), "list not known")
app:open("manga", { entry = wc })
m = app:top()
m:refresh()
text = strings(m)
check(text:find("Source not installed", 1, true) and text:find("WeebCentral", 1, true) and text:find("Install source", 1, true),
    "removed source: Install source before the list is known")
local loads_before = loads
tap(m, "Install source")
check(loads == loads_before + 1, "the tap reads the extension list first")
check(installs[#installs] == "Weeb Central", "…finds Weeb Central for the removed WeebCentral and installs it")
local new_key = "suwayomi:" .. WEEB_ID .. ":/series/01J76XY7E9/weeb-manga"
local moved = app.library[new_key]
check(moved and moved.favorite, "the manga is in the library under the extension's url: " .. tostring(new_key))
check(app:top() == m and m.entry == moved and m.key == new_key, "the manga page shows it now, nothing else opened")
check(moved.read["/chapters/CH01"] and moved.read["/chapters/CH02"] and not moved.read["/chapters/CH03"],
    "read marks carried over (from both copies)")
check(moved.last_page["/chapters/CH02"] == 7 and moved.history.chapter_id == "/chapters/CH02", "page and history too")
check(moved.downloads["/chapters/CH01"] and moved.downloads["/chapters/CH01"].path == H.tmp .. "/books/wc1.cbz"
    and next(wc.downloads) == nil, "the download moved with it (file untouched)")
check(app:isKept(moved, "/chapters/CH01"), "…and opens from the new entry")
check(moved.categories[1] == "Reading" and moved.viewer == "rtl" and moved.source_name == "Weeb Central",
    "categories, reader mode, source name")
check(not wc.favorite and not twin.favorite and app:goneCount() == 0, "the old copies left the library")
check(toasts[#toasts] == "Installed Weeb Central", "said briefly")
m:refresh()
text = strings(m)
check(not text:find("Source not available", 1, true) and text:find("Weeb Central", 1, true), "page: works, source named")
-- Back on the manga page after something else: still the new entry.
m.entry, m.key = wc, app:entryKey(wc)
m:refresh()
check(m.entry == moved, "a page still holding the old entry follows the move")
app:pop()

-- ===================================================== notices (dialogs)
local kk = add("mangakakalot", "solo", "Kakalot Manga", { { id = "solo/chapter-1", number = 1, title = "Chapter 1" } })
confirms = {}
app:openChapter(kk, kk.chapters[1])
local c = confirms[#confirms]
check(c and c.text:find("This chapter is not downloaded", 1, true) and c.text:find("Source not available: Mangakakalot", 1, true),
    "chapter of a missing source: said plainly")
check(select(2, c.text:gsub("\n", "")) == 2, "in three short lines: " .. c.text)
check(c.ok == "Migrate", "nothing on the server for it: Migrate")
check(not c.text:find("What you read", 1, true), "the long text is gone")
local unknown = add("suwayomi:7537715367149829912", "/x", "Nameless", { { id = "/x/1", number = 1, title = "One" } })
confirms = {}
app:openChapter(unknown, unknown.chapters[1])
c = confirms[#confirms]
check(c and c.text:find("Source not available: Source 9912", 1, true) and c.ok == "Migrate",
    "unknown numeric id: a name and Migrate (nothing to install), not the raw id")
confirms = {}
app:downloadChapters(unknown, unknown.chapters)
check(confirms[1] and confirms[1].ok == "Migrate" and #app.queue:list() == 0, "download of it: the same notice, nothing queued")

-- ===================================================== offline: connects at once
online = false
confirms = {}
local queued = #app.queue:list()
local NetworkMgr = require("ui/network/manager")
local enabled = {}
require("device").hasWifiToggle = function() return true end
NetworkMgr.enableWifi = function(_, cb) enabled[#enabled + 1] = cb; return true end
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
NetworkMgr.isWifiOn = function() return false end
require("ui/uimanager").forceRePaint = function() end
app:openChapter(dex, dex.chapters[1])
H.pump()
check(#confirms == 0 and toasts[#toasts] == "Wi-Fi is off. Connecting…" and #enabled == 1,
    "offline: no question, says it connects")
app:netFail(app.net)
check(#app.queue:list() == queued and not app.pending_open, "nothing waits for a connection")
online = true

-- ===================================================== download menu
app:open("manga", { entry = dex })
m = app:top()
m:refresh()
menus = {}
m:downloadMenu()
local labels = {}
for _, it in ipairs(menus[1].items) do labels[#labels + 1] = it.text end
check(table.concat(labels, "|") == "Next chapter|Next 5 chapters|Next 10 chapters|Next 25 chapters|All unread|Delete read",
    "Mihon's download menu: " .. table.concat(labels, "|"))
m:showAllChapters(true)
check(not has_icon(m, "arrow_up") and not has_icon(m, "arrow_down"), "no sort arrow in the chapter list")
check(has_icon(m, "download") and has_icon(m, "filter"), "download menu and filter in its top bar")
m:showAllChapters(false)
-- Delete read: only read, downloaded chapters.
touch(H.tmp .. "/books/d1.cbz"); touch(H.tmp .. "/books/d2.cbz")
dex.downloads = { ["/chapter/1"] = { path = H.tmp .. "/books/d1.cbz", number = 1 },
    ["/chapter/2"] = { path = H.tmp .. "/books/d2.cbz", number = 2 } }
dex.read = { ["/chapter/1"] = true }
confirms = {}
menus[1].items[6].callback()
check(confirms[1] and confirms[1].text:find("Delete 1 read chapter", 1, true), "Delete read asks: " .. tostring(confirms[1] and confirms[1].text))
confirms[1].fn()
check(not dex.downloads["/chapter/1"] and dex.downloads["/chapter/2"] and lfs.attributes(H.tmp .. "/books/d2.cbz", "mode"),
    "only the read one is deleted")
check(toasts[#toasts] == "1 downloaded chapter deleted", "count said")
app:pop()

-- ===================================================== truthful delete counts
touch(H.tmp .. "/books/same.cbz"); touch(H.tmp .. "/books/other.cbz")
local a = add("suwayomi:" .. DEX_ES, "/manga/dup", "Dup", { { id = "/c/1", number = 1 }, { id = "/c/2", number = 2 } })
local b = add("suwayomi:" .. DEX_ES, "/manga/dup-copy", "Dup copy", {})
a.downloads = { ["/c/1"] = { path = H.tmp .. "/books/same.cbz" }, ["/c/1-old"] = { path = H.tmp .. "/books/same.cbz" },
    ["/c/1-older"] = { path = H.tmp .. "/books/same.cbz" }, ["/c/2"] = { path = H.tmp .. "/books/other.cbz" } }
b.downloads = { ["/c/1"] = { path = H.tmp .. "/books/same.cbz" } }
local _, count = app:downloadUsage(a)
check(count == 2, "four records, two files: counted as 2 (" .. count .. ")")
local seen = {}
local _, n1 = app:downloadUsage(a, seen)
local _, n2 = app:downloadUsage(b, seen)
check(n1 + n2 == 2, "a file shared by two library copies counts once")
check(app:deleteAllDownloads(a) == 2, "deleted: 2 files")
check(next(a.downloads) == nil and next(b.downloads) == nil, "every record of a removed file is gone, the other copy's too")
check(not lfs.attributes(H.tmp .. "/books/same.cbz", "mode") and not lfs.attributes(H.tmp .. "/books/other.cbz", "mode"),
    "the files are gone")

-- ===================================================== Browse → Extensions
package.loaded[ALL_KEY] = nil
Ext._cache_read = nil
app.settings:delSetting("suwayomi_extensions_cache")
online = true
loads = 0
app:showTab("browse", { tab = 2 })
local br = app:top()
for _ = 1, 3 do UIManager:_checkTasks() end
check(loads == 1, "opening the Extensions tab loads the whole list")
br:refresh()
text = strings(br)
check(text:find("Weeb Central", 1, true) and text:find("Comick", 1, true), "every extension listed from the first open")
check(not text:find("Search extensions", 1, true) and has_icon(br, "search"), "search is an icon in the top bar")
app:showTab("library")

-- ===================================================== chapter unknown to the server
-- adapter:pages: the server has not listed the chapter yet (its list came
-- from a sync): it reads the manga's chapters, then tries once more.
local fetched = false
local function stub_http()
    local http = { calls = {} }
    function http:request(opts)
        local req = json.decode(opts.body or "{}") or {}
        local q = req.query or ""
        http.calls[#http.calls + 1] = q
        local data
        if q:find("__type", 1, true) then
            data = { __type = { fields = { { name = "fetchMangaAndChapters" }, { name = "addExtensionStore" } } } }
        elseif q:find("chapters(condition:{url", 1, true) then
            data = { chapters = { nodes = fetched and { { id = 77, manga = { sourceId = "123" } } } or {} } }
        elseif q:find("mangas(condition", 1, true) then
            data = { mangas = { nodes = { { id = 5 } } } }
        elseif q:find("fetchMangaAndChapters", 1, true) then
            fetched = true
            data = { fetchMangaAndChapters = { chapters = { { id = 77, name = "Chapter 1", url = "/chapter/new", chapterNumber = 1,
                sourceOrder = 1, mangaId = 5 } } } }
        elseif q:find("fetchChapterPages", 1, true) then
            data = { fetchChapterPages = { pages = { "/api/v1/manga/5/chapter/1/page/0" }, chapter = { id = 77, pageCount = 1 } } }
        else
            error("unexpected query " .. q)
        end
        return { code = 200, headers = {}, body = json.encode({ data = data }) }
    end
    return http
end
local http = stub_http()
local client = Suwayomi.new(http, { url = "https://suwa.example.org", verify_ids = false, direct_images = false })
local adapter = client:makeSource({ id = "123", name = "Test" })
local pages = adapter:pages(http, { id = "/chapter/new" }, { id = "/manga/m", title = "M" })
check(type(pages) == "table" and #pages == 1 and fetched, "unknown chapter: chapter list read, download goes on")
fetched = false
http = stub_http()
client = Suwayomi.new(http, { url = "https://suwa.example.org", verify_ids = false, direct_images = false })
adapter = client:makeSource({ id = "123", name = "Test" })
local old_fetch = http.request
function http:request(opts)
    local req = json.decode(opts.body or "{}") or {}
    if (req.query or ""):find("fetchMangaAndChapters", 1, true) then
        return { code = 200, headers = {}, body = json.encode({ data = { fetchMangaAndChapters = { chapters = {} } } }) }
    end
    return old_fetch(self, opts)
end
local ok, err = pcall(adapter.pages, adapter, http, { id = "/chapter/gone" }, { id = "/manga/m", title = "M" })
check(not ok and err == Suwayomi.CHAPTER_GONE, "still unknown after that: one plain sentence: " .. tostring(err))
check(not tostring(err):find("Suwayomi", 1, true), "…without server words")
-- The download worker hands the manga over.
local qsrc = io.open(app.HERE .. "queue.lua"):read("*a")
check(qsrc:find("source:pages(http, item.chapter, item.manga)", 1, true), "queue passes the manga to pages()")

print(string.format("source_fix: %d checks passed", H.count))
