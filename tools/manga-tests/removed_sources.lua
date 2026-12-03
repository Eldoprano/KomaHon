-- Manga from the sources KomaHon no longer has (the built-in MangaDex and
-- WeebCentral, the catalog sources; removedsources.lua): they stay in the
-- library with their read state and downloads, a downloaded chapter still
-- opens, they say "Source not available" and lead to Migrate, and a Mihon
-- backup or a SyncYomi sync carries them unchanged. No network. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)

local TMP = "/tmp/mangalibrary-removed-sources-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local json = require("dkjson")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
-- The server's extension list is known and has nothing for these: Migrate is the way.
app.extensions.hasFullList = function() return true end
app.covers.start = function() end
app.queue._schedule = function() end
app.downloadDir = function() return TMP .. "/downloads" end
local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
local Backup = dofile(app.HERE .. "backup.lua")
local PB = Backup.PB

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end
local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end

local UIManager = require("ui/uimanager")
local messages, toasts = {}, {}
app.message = function(_, t) messages[#messages + 1] = tostring(t) end
-- (A question is a message here too: its text is what is checked.)
app.confirm = function(_, t) messages[#messages + 1] = tostring(t) end
app.toast = function(_, t) toasts[#toasts + 1] = tostring(t) end
local jobs = 0
local real_job = app.job
app.job = function(self, ...) jobs = jobs + 1; return real_job(self, ...) end
app.http_direct = { request = function(_, req) error("no network in this test: " .. tostring(req.url)) end }
local function find(screen, text) return strings(screen):find(text, 1, true) ~= nil end
local function tap(screen, text)
    local at
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and op.widget.text == text then at = op end
    end
    assert(at, "no '" .. text .. "' on screen")
    local x, y = at.x + 2, at.y + 2
    for i = #screen.hits, 1, -1 do
        local h = screen.hits[i]
        if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + h.h and h.tap then return h.tap() end
    end
    error("'" .. text .. "' is not tappable")
end

-- ------------------------------------------------------- nothing is shipped
local lfs = require("libs/libkoreader-lfs")
check(lfs.attributes(app.HERE .. "sources", "mode") == nil and lfs.attributes(app.HERE .. "catalog", "mode") == nil,
    "no Lua sources in the plugin")
check(next(app.sources) == nil, "no source without a Suwayomi source list")
local Removed = dofile(app.HERE .. "removedsources.lua")
check(#Removed.list == 36, "36 removed sources known by name: " .. #Removed.list)
for _, s in ipairs(Removed.list) do
    check(s.popular == nil and s.search == nil and s.chapters == nil and s.pages == nil, s.id .. " cannot load anything")
end

-- ------------------------------------------------- a library like the author's
-- (weebcentral, mangakakalot, manganato, mangadex next to Suwayomi manga)
local Zip = dofile(app.HERE .. "zip.lua")
local Blitbuffer = require("ffi/blitbuffer")
local function make_cbz(path)
    local bb = Blitbuffer.new(120, 180, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:writePNG(TMP .. "/p.png"); bb:free()
    Zip.write(path, { { path = TMP .. "/p.png", name = "0001.png" } })
end
os.execute("mkdir -p " .. TMP .. "/books")
local UUID, CH_UUID = "a1b2c3d4-0000-1111-2222-333344445555", "c0c0c0c0-0000-1111-2222-333344445555"
local function add(source, manga, chapters, read)
    local e = app:entry(source, manga, true)
    e.chapters, e.read, e.categories = chapters, read, { "Reading" }
    app:setFavorite(e, true)
    return e
end
app.categories[#app.categories + 1] = "Reading"
local wc = add("weebcentral", { id = "01J76XY7E9", title = "Weeb Manga", url = "https://weebcentral.com/series/01J76XY7E9/Weeb-Manga" },
    { { id = "CH02", number = 2, title = "Chapter 2" }, { id = "CH01", number = 1, title = "Chapter 1" } }, { CH01 = true })
wc.downloads = { CH01 = { path = TMP .. "/books/wc1.cbz", title = "Chapter 1", number = 1 } }
wc.last_page = { CH02 = 7 }
wc.history = { chapter_id = "CH02", time = 1700000000, page = 7 }
make_cbz(wc.downloads.CH01.path)
local kk = add("mangakakalot", { id = "solo-read", title = "Kakalot Manga" },
    { { id = "solo-read/chapter-2", number = 2 }, { id = "solo-read/chapter-1", number = 1 } }, { ["solo-read/chapter-1"] = true })
local nato = add("manganato", { id = "nato-read", title = "Nato Manga" },
    { { id = "nato-read/chapter-1", number = 1 } }, {})
local dex = add("mangadex", { id = UUID, title = "Dex Manga" }, { { id = CH_UUID, number = 1 } }, { [CH_UUID] = true })
local SUWA = "suwayomi:2499283573021220255"
local live = add(SUWA, { id = "/manga/" .. UUID:gsub("a1", "ff"), title = "Suwayomi Manga" }, { { id = "/chapter/x", number = 1 } }, {})
app:flush()
-- Read back from the files, as after a restart on the new version.
app:loadLibrary()
app:loadChapterFiles()
wc, kk, nato, dex = app.library["weebcentral:01J76XY7E9"], app.library["mangakakalot:solo-read"],
    app.library["manganato:nato-read"], app.library["mangadex:" .. UUID]
check(wc and kk and nato and dex and app.library[SUWA .. ":" .. live.manga.id], "every entry is still there")
check(wc.favorite and wc.read.CH01 and wc.last_page.CH02 == 7 and wc.history.chapter_id == "CH02"
    and wc.categories[1] == "Reading" and #wc.chapters == 2, "read state, progress, history, categories and chapters kept")
check(wc.downloads.CH01.path == TMP .. "/books/wc1.cbz" and app:isDownloaded(wc, "CH01"), "its download is kept")
check(#app:favorites() == 5, "all five in the library")

-- ------------------------------------------------------------ the state
check(app:sourceGone(wc) and app:sourceGone("mangakakalot") and app:sourceGone("manganato") and app:sourceGone("mangadex"),
    "their sources are gone")
check(not app:sourceGone(SUWA), "a Suwayomi source the server lacks is not gone (installed on demand)")
check(app:goneCount() == 4 and #app:goneEntries() == 4, "four manga to migrate")
check(app:sourceName("weebcentral") == "WeebCentral (not available)" and app:sourceName("mangakakalot", true) == "Mangakakalot"
    and app:sourceName("mangadex", true) == "MangaDex", "names, not ids")
check(app:sourceName("somelua") == "somelua (not available)" and app:sourceGone("somelua"),
    "a source from an old Lua extension server is gone too")

-- Nothing tries the network for them.
jobs = 0
local refresh_err
app:refreshManga(wc, function(err) refresh_err = err end)
check(jobs == 0 and tostring(refresh_err):find("Source not available: WeebCentral", 1, true)
    and refresh_err:find("kept", 1, true), "refresh: said plainly, no request: " .. tostring(refresh_err))
check(select(2, refresh_err:gsub("\n", "")) == 1, "two short lines")
app:downloadChapters(wc, { wc.chapters[1] })
check(messages[#messages]:find("Source not available", 1, true) and #app.queue:list() == 0, "download: not queued")
app:openChapter(wc, wc.chapters[1])
check(messages[#messages]:find("This chapter is not downloaded", 1, true) and messages[#messages]:find("Source not available", 1, true),
    "a chapter that is not downloaded: said plainly")
check(jobs == 0, "no background job was started")

-- The manga page: the state and the way forward; nothing is fetched. (The
-- server's whole extension list is known here, without Weeb Central.)
app.extensions:storeSuwayomiExtensions({ { pkgName = "pkg.other", name = "Other", lang = "en" } })
app:showTab("library")
app:open("manga", { entry = wc })
local ms = app:top()
UIManager:forceRePaint()
check(ms.name == "mangalibrary_manga" and not ms.loading and jobs == 0, "manga page opens without fetching")
check(find(ms, "Source not available") and find(ms, "Migrate") and find(ms, "WeebCentral"), "manga page: Source not available + Migrate")
check(find(ms, "Chapter 1") and find(ms, "Chapter 2"), "its chapters are listed")
tap(ms, "Migrate")
check(app:top().name == "mangalibrary_migrate_sources" or app:top().name == "mangalibrary_migrate", "Migrate opens the migrate flow")
while app:top() ~= ms do app:pop() end
app:pop()
-- A Suwayomi manga whose source the server does not run.
app.extensions.hasFullList = nil -- the list is not known again
app:open("manga", { entry = app.library[SUWA .. ":" .. live.manga.id] })
check(find(app:top(), "Source not available") and find(app:top(), "Migrate") and not find(app:top(), "Install source"),
    "a Suwayomi source nothing can install: Migrate, no install offer")
app:pop()

-- A downloaded chapter still opens (offline): the reader gets its file.
app:openChapter(wc, wc.chapters[2])
check(app.reading and app.reading.chapter_id == "CH01" and jobs == 0, "downloaded chapter of a removed source opens")
if app.opening_popup then dofile(app.HERE .. "reading.lua").openDone(app) end
app.reading = nil

-- ----------------------------------------------- Mihon backup and sync
local resolve = app:mihonResolver()
local out = Backup.fromLibrary(app.library, app.categories)
local by_title = {}
for _, bm in ipairs(out.backupManga) do by_title[bm.title] = bm end
local names = {}
for _, s in ipairs(out.backupSources) do names[s.sourceId] = s.name end
local b = by_title["Weeb Manga"]
check(b.source == "2131019126180322627" and names[b.source] == "Weeb Central" and b.url == "/series/01J76XY7E9/Weeb-Manga",
    "WeebCentral goes out as Mihon's Weeb Central: " .. tostring(b.source) .. " " .. tostring(b.url))
local urls = {}
for _, c in ipairs(b.chapters) do urls[c.url] = c end
check(urls["/chapters/CH01"] and urls["/chapters/CH01"].read and urls["/chapters/CH02"].lastPageRead == 6, "its chapters and read state too")
b = by_title["Kakalot Manga"]
check(b.source == Backup.sourceId("Mangakakalot", "en", 1) and b.url == "/manga/solo-read" and b.memo == '{"slug":"solo-read"}'
    and b.chapters[1].url:find("^https://www%.katamanga%.com/manga/solo%-read/chapter%-"), "Mangakakalot: Mihon id, url and memo")
check(by_title["Nato Manga"].source == "1024627298672457456", "Manganato: the extension's own id")
check(by_title["Dex Manga"].source == "2499283573021220255" and by_title["Dex Manga"].url == "/manga/" .. UUID, "MangaDex")
check(by_title["Suwayomi Manga"].source == "2499283573021220255", "next to a Suwayomi manga of the same Mihon source")

-- ...and comes back to the same entries (what a sync does), plus one manga
-- added on the phone from that same Mihon source, which is a Suwayomi manga.
out.backupManga[#out.backupManga + 1] = { source = "2131019126180322627", url = "/series/NEWONE/New-On-Phone",
    title = "New On Phone", favorite = true }
local back = Backup.toLibrary(Backup.decode(Backup.encode(out)), { resolve_source = resolve, suwayomi_fallback = true })
local keys = {}
for key in pairs(back.library) do keys[#keys + 1] = key end
table.sort(keys)
check(back.library["weebcentral:01J76XY7E9"] and back.library["mangakakalot:solo-read"] and back.library["manganato:nato-read"]
    and back.library["mangadex:" .. UUID] and back.library[SUWA .. ":" .. live.manga.id], "round trip keeps every key: " .. table.concat(keys, " | "))
check(#keys == 6 and back.stats.skipped == 0, "nothing dropped, nothing doubled")
local w2 = back.library["weebcentral:01J76XY7E9"]
check(w2.read.CH01 and not w2.read.CH02 and w2.last_page.CH02 == 7 and #w2.chapters == 2, "read state back under our chapter ids")
check(back.library["suwayomi:2131019126180322627:/series/NEWONE/New-On-Phone"], "a new manga of that Mihon source is a Suwayomi manga")
-- A second export of what came back is the same backup for these manga.
local again = Backup.fromLibrary({ ["weebcentral:01J76XY7E9"] = w2, ["mangakakalot:solo-read"] = back.library["mangakakalot:solo-read"] }, {})
table.sort(again.backupManga, function(x, y) return x.title < y.title end)
check(again.backupManga[2].url == "/series/01J76XY7E9/Weeb-Manga" and again.backupManga[1].memo == '{"slug":"solo-read"}'
    and again.backupManga[1].source == by_title["Kakalot Manga"].source, "a second round gives the same Mihon entries")
-- A library without such manga: the removed sources are not used at all.
do
    local saved = {}
    for key, e in pairs(app.library) do if app:sourceGone(e) then saved[key] = e; app.library[key] = nil end end
    local fresh = Backup.toLibrary(Backup.decode(Backup.encode(out)), { resolve_source = app:mihonResolver(), suwayomi_fallback = true })
    for key in pairs(fresh.library) do check(key:find("^suwayomi:"), "fresh library: only Suwayomi manga: " .. key) end
    for key, e in pairs(saved) do app.library[key] = e end
    app.lib_gen = (app.lib_gen or 0) + 1
end

-- ------------------------------------------------------------ the way forward
app:showTab("browse", { tab = 3 })
local rows = app:top():migrateRows()
check(rows[1].title == "Migrate 4 manga from removed sources", "Browse → Migrate leads with them: " .. tostring(rows[1].title))
local subs = {}
for _, r in ipairs(rows) do if r.title then subs[r.title] = r.subtitle end end
check(subs.WeebCentral == "Source not available" and subs.Mangakakalot == "Source not available", "per source: not available")
app:showTab("more")
check(find(app:top(), "Migrate 4 manga from removed sources"), "More tab: the same entry")
rows[1].cb()
local mg = app:top()
check(mg.name == "mangalibrary_migrate" and find(mg, "4 manga from sources no longer available"), "the list to go through")
check(find(mg, "Weeb Manga") and find(mg, "Kakalot Manga") and find(mg, "Nato Manga") and find(mg, "Dex Manga")
    and not find(mg, "Suwayomi Manga"), "only the manga of removed sources")

-- Migrate one to a source that works (a stub here; on a device a Suwayomi source).
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
local stub = dofile(root .. "/tools/manga-tests/fakesources.lua").install(app, "stub")
function stub:chapters()
    return { { id = "n3", number = 3, title = "Chapter 3" }, { id = "n2", number = 2, title = "Chapter 2" },
        { id = "n1", number = 1, title = "Chapter 1" } }
end
app.online = function(_, fn) fn() end
check(app:goneCount() == 4, "still four after the sources were reloaded")
mg:run(wc, stub, { id = "weeb-new", title = "Weeb Manga" }, true)
local moved = app.library["stub:weeb-new"]
check(moved and moved.favorite and moved.read.n1 and not moved.read.n2 and moved.categories[1] == "Reading",
    "migrated: read chapters carried over by number, categories too")
check(not wc.favorite and app:goneCount() == 3 and #app:goneEntries() == 3, "one fewer to migrate")
check(wc.downloads.CH01 and lfs.attributes(wc.downloads.CH01.path, "mode") == "file", "the old download is not deleted by the migration")

print("removed source checks passed: " .. count)
os.exit(0)
