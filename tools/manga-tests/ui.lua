-- New UI smoke + logic checks with real KOReader widgets (SDL dummy display).
local root = assert(arg[1], "Pass repository root")
os.execute("rm -rf /tmp/mangalibrary-ui-test && mkdir -p /tmp/mangalibrary-ui-test")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-ui-test/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local lfs = require("libs/libkoreader-lfs")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local registered
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function(_, v) registered = v end } } }
local app = plugin.app
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
check(registered == plugin, "registered to main menu")
check(next(app.sources) == nil, "no source without a cached source list")
dofile(root .. "/tools/manga-tests/fakesources.lua").install(app, "stub")
check(app.sources.stub, "stub source registered")
check(#app.source_errors == 0, "no source load errors: " .. table.concat(app.source_errors, ", "))
-- Chapter ordering
local App = app
local sorted = App.sortChapters({ { id = "b", number = 2 }, { id = "a", number = 1 }, { id = "x" }, { id = "c", number = 1.5 } }, false)
check(sorted[1].id == "a" and sorted[2].id == "c" and sorted[3].id == "b" and sorted[4].id == "x", "ascending chapter sort")
local desc = App.sortChapters({ { id = "b", number = 2 }, { id = "a", number = 1 } }, true)
check(desc[1].id == "b", "descending chapter sort")
-- Entry lifecycle
local entry = app:entry("stub", { id = "m1", title = "Test Manga", cover_url = "https://example.org/c.jpg" })
check(entry and not entry.favorite, "browsed entry is not in library")
app:mergeFetched(entry, { description = "D", status = "ongoing" }, {
    { id = "1", number = 1, title = "Ch 1" }, { id = "2", number = 2, title = "Ch 2" }, { id = "3", number = 3, title = "Ch 3" } })
check(entry.manga.description == "D" and #entry.chapters == 3, "details merged")
app:setFavorite(entry, true)
check(entry.favorite and #app:favorites() == 1, "added to library")
check(#app:updatesFeed() == 0, "initial chapters are not updates")
local new = app:mergeFetched(entry, nil, { { id = "1", number = 1 }, { id = "2", number = 2 }, { id = "3", number = 3 }, { id = "4", number = 4, title = "Ch 4" } })
check(#new == 1 and #app:updatesFeed() == 1 and app:updatesFeed()[1].chapter.id == "4", "new chapter appears in updates")
check(app:unreadCount(entry) == 4, "unread count")
app:markRead(entry, { "1", "2" }, true)
check(app:unreadCount(entry) == 2 and app:readCount(entry) == 2, "mark read")
local nxt = app:nextToRead(entry)
check(nxt and nxt.id == "3", "next to read is chapter 3")
app:recordHistory(entry, "3", 7)
local resume, resuming = app:nextToRead(entry)
check(resume.id == "3" and resuming and entry.last_page["3"] == 7, "resume from history")
check(app:nextChapter(entry, { id = "3" }).id == "4", "next chapter")
app:setPref("incognito", true); app:recordHistory(entry, "4", 2)
check(entry.history.chapter_id == "3", "incognito skips history"); app:setPref("incognito", false)
-- Categories and library filters
app.categories[#app.categories + 1] = "Reading"
entry.categories = { "Reading" }
check(#app:favorites("Reading") == 1 and #app:favorites("") == 0, "category membership")
-- Every screen builds without error
local function screen(fn, name)
    local ok, err = pcall(fn)
    check(ok, name .. ": " .. tostring(err))
    UIManager:forceRePaint()
end
app.covers.start = function() end
app.queue._schedule = function() end
for _, tab in ipairs({ "library", "updates", "history", "browse", "more" }) do
    screen(function() app:showTab(tab) end, "tab " .. tab)
    check(app:top() and app:top().closed == false, "tab visible " .. tab)
end
screen(function() local s = app:top(); s.tab = 2; s:refresh(); s.tab = 3; s:refresh() end, "browse extensions/migrate")
screen(function() app:open("manga", { entry = entry }) end, "manga screen")
local ms = app:top()
check(ms.name == "mangalibrary_manga", "manga screen on top")
ms:toggle("1"); check(next(ms.selected), "chapter selection"); ms:markSelected(false)
check(not entry.read["1"], "selection mark unread")
for _, kind in ipairs({ "settings", "library_display", "chapters", "languages", "repos", "suwayomi", "trackers", "data" }) do
    screen(function() app:open("options", { kind = kind }) end, "options " .. kind)
    -- Evaluate every check/radio getter.
    for _, row in ipairs(app:top().rows or {}) do
        if row.check then row.check() end
        if row.radio then row.radio() end
    end
    app:pop()
end
for _, name in ipairs({ "downloads", "categories", "stats" }) do
    screen(function() app:open(name, {}) end, name)
    app:pop()
end
screen(function() app:open("categories", { assign = { entry } }) end, "assign categories")
app:top():apply()
check(#entry.categories == 1, "assign keeps checked category")
screen(function() app:open("tracking", { entry = entry }) end, "tracking")
app:pop()
-- A login that expired and could not be renewed (its token was cleared) is
-- shown as logged out, on the settings page and on a manga's tracking page.
do
    local saved = app.settings:readSetting("trackers")
    local function anilist_row()
        app:open("options", { kind = "trackers" })
        local found
        for _, row in ipairs(app:top().rows or {}) do
            if row.title == "AniList" then found = row.subtitle end
        end
        app:pop()
        return tostring(found)
    end
    local function tracking_texts()
        app:open("tracking", { entry = entry })
        local top, seen = app:top(), {}
        local real_text = top.text
        top.text = function(self, str, ...) seen[#seen + 1] = tostring(str); return real_text(self, str, ...) end
        top:refresh()
        app:pop()
        return table.concat(seen, "\n")
    end
    app.settings:saveSetting("trackers", { anilist = { token = "test-token" } })
    check(anilist_row():find("Logged in", 1, true), "a tracker with a token shows as logged in")
    app.settings:saveSetting("trackers", { anilist = { expires = 1 } })
    check(anilist_row():find("Tap to log in", 1, true), "a cleared login shows as logged out: " .. anilist_row())
    local texts = tracking_texts()
    local n = select(2, texts:gsub("Not logged in", ""))
    local Trackers = dofile(root .. "/plugins/mangalibrary.koplugin/trackers/init.lua")
    check(n == #Trackers.list(), "and the tracking page offers to log in for all " .. #Trackers.list() .. ", got " .. n)
    app.settings:saveSetting("trackers", saved)
end
-- Library filter: downloaded only hides entries without files
app:showTab("library")
local lib = app:top()
check(#lib:entries(nil) == 1, "library lists entry")
app:setPref("downloaded_only", true)
check(#lib:entries(nil) == 0, "downloaded-only filter")
app:setPref("downloaded_only", false)
lib.query = "nothing"; check(#lib:entries(nil) == 0, "library search"); lib.query = nil
-- Queue controls
local source = app.sources.stub
local job = app.queue:enqueue(source, entry.manga, entry.chapters[3])
local job2 = app.queue:enqueue(source, entry.manga, entry.chapters[4])
app.queue:prioritize(job2.id)
check(app.queue:list()[1].id == job2.id, "prioritize moves job to front")
app.queue:pause(); check(app.queue:isPaused(), "pause"); app.queue:resume(); check(not app.queue:isPaused(), "resume")
check(app.queue:cancelAll() == 2, "cancel all")
check(app:jobFor(entry, "3").status == "cancelled", "job lookup")
-- Saves: chapters live in per-manga files, the settings file stays small,
-- and a reload brings both back.
app:flush()
check(require("luasettings"):open(app.settings.file):readSetting("library") == nil, "library kept out of the settings file")
local entry_path = app:libraryDir() .. "/" .. require("ffi/sha2").md5(app:entryKey(entry)) .. ".lua"
local rec = dofile(entry_path)
local stored = rec.entry
check(rec.key == app:entryKey(entry) and stored.chapters == nil and entry.chapters and #entry.chapters >= 3,
    "one file per manga, chapters kept out of it")
-- Only the manga that changed is rewritten.
local other_key
for k in pairs(app.library) do if k ~= app:entryKey(entry) then other_key = k; break end end
local other_path = other_key and (app:libraryDir() .. "/" .. require("ffi/sha2").md5(other_key) .. ".lua")
local other_mtime = other_path and lfs.attributes(other_path, "modification")
local before_text = app.entry_saved[app:entryKey(entry)]
app:recordHistory(entry, entry.chapters[1].id, 3)
app:flush()
check(app.entry_saved[app:entryKey(entry)] ~= before_text and dofile(entry_path).entry.history.page == 3,
    "progress written to that manga's file")
check(not other_path or lfs.attributes(other_path, "modification") == other_mtime, "other manga untouched")
-- A fresh load reads the per-manga files back.
local saved_library = app.library
app:loadLibrary()
local reloaded = app.library[app:entryKey(entry)]
check(reloaded and reloaded.history and reloaded.history.page == 3, "library reloads from its files")
local saved_entry_text = app.entry_saved
-- Older versions kept the library inside the settings file: it moves out.
app.settings:saveSetting("library", { ["stub:legacy-1"] = { source = "stub", favorite = true,
    manga = { id = "legacy-1", title = "Legacy" }, read = { c1 = true } } })
app:loadLibrary()
app:flush()
local legacy_file = app:libraryDir() .. "/" .. require("ffi/sha2").md5("stub:legacy-1") .. ".lua"
check(app.settings:readSetting("library") == nil and lfs.attributes(legacy_file, "mode") == "file"
    and dofile(legacy_file).entry.read.c1, "old settings-file library migrated to per-manga files")
os.remove(legacy_file)
-- Put the live table back: the download queue holds a reference to it.
app.library, app.entry_saved = saved_library, saved_entry_text
local saved_chapters = entry.chapters
entry.chapters = nil
app:loadChapterFiles()
check(entry.chapters and #entry.chapters == #saved_chapters, "chapters reload from their own file")
-- Queue overflow never raises into a tap handler.
local real = app.queue.enqueue
app.queue.enqueue = function() error("queue full") end
local messaged
local real_message = app.message
app.message = function() messaged = true end
check(app:enqueue(source, entry.manga, entry.chapters[1]) == nil and messaged, "full queue shows a message")
app.queue.enqueue, app.message = real, real_message
-- Delete after read applies only to chapters finished in the reader.
app:setPref("keep_read_chapters", 0)
local deleted = 0
local real_delete = app.deleteDownloads
app.deleteDownloads = function() deleted = deleted + 1 end
app:markRead(entry, { "1" }, true)
check(deleted == 0, "manual mark read keeps downloads")
app:markRead(entry, { "2" }, true, { from_reader = true })
check(deleted == 1, "reader mark read deletes")
app.deleteDownloads = real_delete
app:setPref("keep_read_chapters", 3)
-- SyncYomi results are applied into the live entry objects.
do
    local key = app:entryKey(entry)
    local same = entry
    entry.read = { ["1"] = true }
    entry.last_page = { ["3"] = 5 }
    entry.downloads = { ["2"] = { path = "/x.cbz" } }
    local before = { [key] = { ["1"] = true } }
    entry.read["2"] = true -- read on this device while the sync ran
    local incoming = { source = entry.source, manga = entry.manga, favorite = true,
        read = { ["3"] = true }, last_page = { ["3"] = 9, ["4"] = 2 }, downloads = {} }
    app:applySynced(before, { [key] = incoming })
    check(app.library[key] == same, "sync keeps the entry object")
    check(same.read["3"] and same.read["2"] and not same.read["1"], "sync read state: remote + read meanwhile")
    check(same.last_page["3"] == 9 and same.last_page["4"] == 2, "sync keeps the furthest page")
    check(same.downloads["2"], "sync keeps local downloads")
    app:applySynced({ [key] = {} }, {})
    check(app.library[key] == same and same.favorite == false, "removed elsewhere: files kept, out of library")
    -- Auto sync stays quiet without a server and while reading.
    local ran = false
    local real = app.syncNow
    app.syncNow = function() ran = true end
    app:autoSync("open")
    check(not ran, "no auto sync without SyncYomi set up")
    app.settings:saveSetting("syncyomi", { url = "https://sync.example", api_key = "k" })
    app.reading = { key = key }
    app:autoSync("read")
    check(not ran, "no auto sync while a chapter is open")
    app.reading = nil
    app.last_sync_attempt = nil
    local UIM = require("ui/uimanager")
    local real_schedule, scheduled = UIM.scheduleIn, {}
    UIM.scheduleIn = function(_, delay, fn) scheduled[#scheduled + 1] = { delay = delay, fn = fn } end
    app:autoSync("read")
    check(not ran, "auto sync after reading waits")
    local first_timer = app.sync_read_timer
    app:autoSync("read"); app:autoSync("read")
    check(#scheduled == 3 and scheduled[3].delay == App.SYNC_READ_DELAY and app.sync_read_timer ~= first_timer,
        "each chapter read restarts the wait")
    app.reading = { key = key }
    app.sync_read_timer()
    check(not ran, "the wait ending while a chapter is open does not sync")
    app.reading = nil
    app:autoSync("read")
    check(app.sync_read_timer ~= nil and not ran, "read again re-arms the single timer")
    local timer = app.sync_read_timer
    UIM.scheduleIn = real_schedule
    timer()
    check(ran, "one sync after the quiet period")
    check(app.sync_read_pending == false, "pending read cleared by the sync")
    ran = false
    app:autoSync("network")
    check(not ran, "auto sync is throttled")
    app.last_sync_attempt = os.time() - 300
    app:autoSync("resume")
    check(not ran, "wake/Wi-Fi syncs wait longer between runs")
    app.last_sync_attempt = os.time() - 700
    app:autoSync("resume")
    check(ran, "wake sync after the gap")
    app.syncNow = real
    app.settings:delSetting("syncyomi")
end
-- An extension changed its chapter URLs (real case: MangaFire, phone on an
-- older extension than the Suwayomi server): read state follows by number,
-- and the renamed chapters are not reported as new.
do
    local key = "suwayomi:6084907896154116083:/manga/alien-99.6j3p"
    local e = { source = "suwayomi:6084907896154116083", favorite = true, categories = {},
        manga = { id = "/manga/alien-99.6j3p", title = "Alien 9" },
        chapters = { { id = "/read/a/en/chapter-2", number = 2 }, { id = "/read/a/en/chapter-1", number = 1 } },
        fetched = { ["/read/a/en/chapter-2"] = 0, ["/read/a/en/chapter-1"] = 0 },
        read = { ["/read/a/en/chapter-1"] = true }, last_page = { ["/read/a/en/chapter-2"] = 7 }, bookmarks = {} }
    app.library[key] = e
    local new = app:mergeFetched(e, nil, {
        { id = "/manga/a/3-chapter-3-en", number = 3 },
        { id = "/manga/a/2-chapter-2-en", number = 2 },
        { id = "/manga/a/1-chapter-1-en", number = 1 } })
    check(e.read["/manga/a/1-chapter-1-en"] and not e.read["/manga/a/2-chapter-2-en"]
        and e.last_page["/manga/a/2-chapter-2-en"] == 7 and e.read["/read/a/en/chapter-1"], "read state carried by chapter number")
    check(#new == 1 and new[1].number == 3, "only the really new chapter counts as new")
    app.library[key] = nil
end
-- A source that lists no chapters at all (a block page, a changed site)
-- does not empty a manga that had chapters.
do
    local key = "stub:empty-list"
    local list = { { id = "c2", number = 2 }, { id = "c1", number = 1 } }
    local e = { source = "stub", favorite = true, manga = { id = "empty-list", title = "Keeps its chapters" },
        chapters = list, fetched = { c1 = 0, c2 = 0 }, read = { c1 = true } }
    app.library[key] = e
    local new, problem = app:mergeFetched(e, { description = "Still updated" }, {})
    check(e.chapters == list and #e.chapters == 2, "an empty chapter list from the source keeps the saved one")
    check(#new == 0 and type(problem) == "string", "and is reported as a problem")
    check(e.manga.description == "Still updated", "details are still taken")
    local fresh = { source = "stub", manga = { id = "empty-new", title = "No chapters yet" } }
    app.library["stub:empty-new"] = fresh
    new, problem = app:mergeFetched(fresh, nil, {})
    check(problem == nil and type(fresh.chapters) == "table" and #fresh.chapters == 0,
        "a manga that never had chapters may have none")
    -- refreshManga passes the problem on; a library update counts it as failed.
    local real_job, real_source = app.job, app.sources.stub
    app.sources.stub = { id = "stub", name = "Stub", chapters = function() return {} end }
    app.job = function(_, fn, on_done) on_done(fn({})); return {} end
    local got_err, got_entry
    app:refreshManga(e, function(err, current) got_err, got_entry = err, current end)
    check(type(got_err) == "string" and got_entry == e and #e.chapters == 2, "refreshing reports it and keeps the list")
    app.job, app.sources.stub = real_job, real_source
    app.library[key], app.library["stub:empty-new"] = nil, nil
end
-- Restoring a backup over a manga that is already here adds what the backup
-- knows: page positions, tracker links, Mihon's scanlator filter.
do
    local key = "stub:restore-merge"
    local cur = { source = "stub", favorite = true, manga = { id = "restore-merge", title = "Here already" },
        chapters = { { id = "c1", number = 1 } }, read = { c1 = true }, last_page = { c2 = 9 }, trackers = {},
        date_added = 2000 }
    app.library[key] = cur
    app:flush()
    app:open("backup", {})
    local scr = app:top()
    local added, updated = scr:merge({ categories = {}, library = {
        [key] = { source = "stub", favorite = true, manga = { id = "restore-merge", title = "Here already" },
            chapters = { { id = "c1", number = 1 } }, read = { c3 = true },
            last_page = { c2 = 4, c5 = 12 }, date_added = 1000, viewer = "webtoon",
            trackers = { anilist = { remote_id = 42, progress = 5 } },
            mihon = { source_id = "2499283573021220255", excluded_scanlators = { "Group" }, notes = "n" } },
        ["stub:restore-new"] = { source = "stub", favorite = true, read = {},
            manga = { id = "restore-new", title = "New from backup" } } } })
    app:pop()
    check(added == 1 and updated == 1 and app.library[key] == cur, "restore merges into the existing manga")
    check(cur.read.c1 and cur.read.c3, "read marks of both sides")
    check(cur.last_page.c5 == 12 and cur.last_page.c2 == 9, "page positions from the backup, the furthest one wins")
    check(cur.trackers.anilist and cur.trackers.anilist.remote_id == 42, "tracker links from the backup")
    check(cur.mihon and cur.mihon.excluded_scanlators[1] == "Group" and cur.mihon.notes == "n", "Mihon's scanlator filter and notes")
    check(cur.date_added == 1000 and cur.viewer == "webtoon", "date added and reader mode")
    check(app.dirty_keys and app.dirty_keys[key] and app.dirty_keys["stub:restore-new"] and not app.dirty_all,
        "only the restored manga are written")
    app:flush()
    app.library[key], app.library["stub:restore-new"] = nil, nil
    app:save(); app:flush()
end
-- A finished chapter opens at its first page again; the page of a chapter
-- left through "previous chapter" in the reader is saved.
do
    local key = "stub:page-memory"
    local e = { source = "stub", favorite = true, manga = { id = "page-memory", title = "Pages" },
        chapters = { { id = "p1", number = 1 }, { id = "p2", number = 2 } }, read = {}, fetched = {},
        downloads = { p1 = { path = "/tmp/mangalibrary-ui-p1.cbz" }, p2 = { path = "/tmp/mangalibrary-ui-p2.cbz" } } }
    app.library[key] = e
    app:recordHistory(e, "p2", 4)
    check(e.last_page.p2 == 4, "a page in an unfinished chapter is remembered")
    app:markRead(e, { "p2" }, true)
    app:recordHistory(e, "p2", 9) -- the reader's late save and its close hook
    check(e.last_page.p2 == nil and e.history.chapter_id == "p2", "a finished chapter keeps no page")
    app:markRead(e, { "p2" }, false)
    check(e.last_page.p2 == nil, "marked unread it starts at page 1")
    app:recordHistory(e, "p2", 6)
    app:markRead(e, { "p2" }, false)
    check(e.last_page.p2 == 6, "an unfinished chapter marked unread keeps its page")
    e.last_page.p2 = nil
    -- In the reader on chapter 2, page 3, not saved yet; go to chapter 1.
    local Reading = dofile(root .. "/plugins/mangalibrary.koplugin/reading.lua")
    local real_dl, real_ahead, real_configure = app.isDownloaded, app.downloadAhead, Reading.configure
    app.isDownloaded = function(_, entry, id) return entry.downloads[tostring(id)] end
    app.downloadAhead = function() end
    app.reading = { key = key, chapter_id = "p2", path = e.downloads.p2.path, page = 3, ready = true }
    local switched
    local fake_ui = { document = { file = e.downloads.p2.path }, switchDocument = function(_, path) switched = path end }
    check(Reading.gotoChapter(app, fake_ui, -1) ~= false and switched == e.downloads.p1.path, "previous chapter opens")
    check(e.last_page.p2 == 3, "the page of the chapter left behind is saved, got " .. tostring(e.last_page.p2))
    check(e.history.chapter_id == "p1", "history points at the chapter now open")
    app.isDownloaded, app.downloadAhead, Reading.configure = real_dl, real_ahead, real_configure
    app.reading, app.last_reading = nil, nil
    app.library[key] = nil
    app:save(); app:flush()
end
-- Setting categories for several manga leaves alone the ones only some of
-- them are in.
do
    local saved_cats = {}
    for i, c in ipairs(app.categories) do saved_cats[i] = c end
    for i = #app.categories, 1, -1 do app.categories[i] = nil end
    for i, c in ipairs({ "Action", "Paused", "Shared" }) do app.categories[i] = c end
    local function fav(id, cats)
        local e = { source = "stub", favorite = true, manga = { id = id, title = id }, categories = cats, read = {} }
        app.library["stub:" .. id] = e
        return e
    end
    local a, b, c = fav("cat-a", { "Paused", "Shared" }), fav("cat-b", { "Shared" }), fav("cat-c", { "Shared" })
    app:flush()
    app:open("categories", { assign = { a, b, c } })
    local scr = app:top()
    check(scr.checked.Shared == true and scr.checked.Paused == "some" and scr.checked.Action == false,
        "all / some / none are told apart")
    scr.checked.Action = true -- the reader ticks one category to add
    scr:apply()
    check(table.concat(a.categories, ",") == "Action,Paused,Shared", "a manga keeps the category only it was in: "
        .. table.concat(a.categories, ","))
    check(table.concat(b.categories, ",") == "Action,Shared" and table.concat(c.categories, ",") == "Action,Shared",
        "the others get the new one and nothing else")
    check(not app.dirty_all, "only those manga are saved")
    app:open("categories", { assign = { a, b, c } })
    scr = app:top()
    scr.checked.Paused = true; scr.checked.Shared = false
    scr:apply()
    check(table.concat(b.categories, ",") == "Action,Paused" and table.concat(a.categories, ",") == "Action,Paused",
        "ticking a mixed category adds it to all, unticking removes from all")
    app.library["stub:cat-a"], app.library["stub:cat-b"], app.library["stub:cat-c"] = nil, nil, nil
    for i = #app.categories, 1, -1 do app.categories[i] = nil end
    for i, name in ipairs(saved_cats) do app.categories[i] = name end
    app:save(); app:flush()
end
-- Download progress does not redraw screens that show no downloads.
do
    for _, name in ipairs({ "history", "stats" }) do
        if name == "history" then app:showTab("history") else app:open(name, {}) end
        local scr = app:top()
        local builds, real_build = 0, scr.build
        scr.build = function(...) builds = builds + 1; return real_build(...) end
        app:notifyTop("queue"); app:notifyTop("queue")
        check(builds == 0, name .. " is not rebuilt for download progress, built " .. builds)
        app:notifyTop("sync")
        check(builds == 1, name .. " still redraws when the library changed")
        scr.build = nil
        if name ~= "history" then app:pop() end
    end
    app:open("downloads", {})
    local scr = app:top()
    local builds, real_build = 0, scr.build
    scr.build = function(...) builds = builds + 1; return real_build(...) end
    app:notifyTop("queue")
    check(builds == 1, "the download queue page does follow the progress")
    scr.build = nil
    app:pop()
end
-- A library update that found new chapters still says how many manga failed.
do
    local UIManager = require("ui/uimanager")
    local saved_lib = {}
    for k, e in pairs(app.library) do saved_lib[k] = e; app.library[k] = nil end
    local function fav(id, list)
        local e = { source = "stub", favorite = true, manga = { id = id, title = id },
            chapters = list, fetched = {}, read = {}, keep_updated = true }
        for _, c in ipairs(list) do e.fetched[c.id] = 0 end
        app.library["stub:" .. id] = e
        return e
    end
    fav("upd-ok", { { id = "c1", number = 1 } })
    fav("upd-bad", { { id = "c1", number = 1 } })
    local real = { job = app.job, source = app.sources.stub, online = app.online, toast = app.toast,
        tick = UIManager.nextTick, notify = app.notifyTop }
    local detail_requests = {}
    app.sources.stub = { id = "stub", name = "Stub", chapters = function(_, _, manga)
        if manga.id == "upd-bad" then error("HTTP 503 from example.org", 0) end
        return { { id = "c2", number = 2 }, { id = "c1", number = 1 } }
    end, details = function(_, _, manga)
        detail_requests[#detail_requests + 1] = manga.id
        return { id = manga.id, title = manga.id, status = "ongoing" }
    end }
    app.job = function(_, fn, on_done, on_error)
        local ok, result = pcall(fn, {})
        if ok then on_done(result) else on_error(tostring(result)) end
        return {}
    end
    app.online = function(_, fn) return fn() end
    app.notifyTop = function() end
    UIManager.nextTick = function(_, fn) return fn() end
    local said
    app.toast = function(_, text) said = text end
    app:updateLibrary()
    local summary = said
    -- Details cost a request to the site per manga: fetched with the first
    -- update, then left alone for a day.
    table.sort(detail_requests)
    check(table.concat(detail_requests, " ") == "upd-bad upd-ok", "the first update also fetches details")
    detail_requests, app.update_job = {}, nil -- (the synchronous job stub leaves it set)
    app:updateLibrary()
    check(table.concat(detail_requests, " ") == "upd-bad", "an update soon after fetches only chapter lists (and what failed)")
    app.library["stub:upd-ok"].details_update = os.time() - 2 * 86400
    detail_requests, app.update_job = {}, nil -- (the synchronous job stub leaves it set)
    app:updateLibrary()
    table.sort(detail_requests)
    check(table.concat(detail_requests, " ") == "upd-bad upd-ok", "details are fetched again after a day")
    said, app.update_job = summary, nil
    UIManager.nextTick = real.tick
    app.job, app.sources.stub, app.online, app.toast, app.notifyTop = real.job, real.source, real.online, real.toast, real.notify
    check(type(said) == "string" and said:find("1 new chapter", 1, true) and said:find("1 failed", 1, true),
        "update summary names new chapters and failures: " .. tostring(said))
    for k in pairs(app.library) do app.library[k] = nil end
    for k, e in pairs(saved_lib) do app.library[k] = e end
end
-- The Suwayomi catalogue (~1700 rows) must not bloat the settings file.
do
    app.settings:saveSetting("suwayomi", { url = "http://server.lan:4567" })
    app.extensions:storeSuwayomiExtensions({
        { pkg = "a", pkgName = "a", name = "A", installed = true, icon_headers = { Authorization = "Basic secret" } },
        { pkg = "b", pkgName = "b", name = "B" },
        { pkg = "c", pkgName = "c", name = "C", has_update = true, installed = true } })
    local stored = app.settings:readSetting("suwayomi_extensions")
    check(#stored == 2 and stored[1].pkg == "a" and stored[1].icon_headers == nil, "only installed extensions stored, no auth headers")
    check(#app.extensions:suwayomiExtensions() == 3, "full catalogue kept in memory")
    app.settings:delSetting("suwayomi"); app.settings:delSetting("suwayomi_extensions")
    package.loaded["mangalibrary.suwayomi_extensions_all"] = nil
end
-- Read online: temporary downloads don't count as downloaded, an explicit
-- download keeps them, and expired ones are removed.
do
    local e = app:entry("stub", { id = "tmp1", title = "Temp" }, true)
    local dir = "/tmp/mangalibrary-ui-temp"
    os.execute("rm -rf " .. dir .. " && mkdir -p " .. dir)
    local function file(name) local p = dir .. "/" .. name; local f = io.open(p, "w"); f:write("x"); f:close(); return p end
    e.chapters = { { id = "a", number = 1 }, { id = "b", number = 2 }, { id = "c", number = 3 } }
    e.downloads = {
        a = { path = file("a.cbz"), temporary = true, expires = os.time() - 10 },
        b = { path = file("b.cbz"), temporary = true, expires = os.time() + 3600 },
        c = { path = file("c.cbz") },
    }
    check(app:downloadedCount(e) == 1, "read-online chapters are not counted as downloaded")
    check(app:isDownloaded(e, "b") and not app:isKept(e, "b"), "read-online chapter opens but is not kept")
    app:pruneTemporary()
    check(e.downloads.a == nil and io.open(dir .. "/a.cbz") == nil, "expired read-online chapter removed")
    check(e.downloads.b and e.downloads.c, "others stay")
    check(app:keepDownload(e, "b") and app:isKept(e, "b") and app:downloadedCount(e) == 2, "download button keeps it")
    -- The queue: an explicit download clears the temporary flag of a queued read.
    local q = app.queue
    local src = { id = "stub" }
    local item = q:enqueue(src, e.manga, { id = "z", title = "Z" }, { temporary = true })
    check(item.temporary == true, "queued for reading online")
    local again = q:enqueue(src, e.manga, { id = "z", title = "Z" })
    check(again == item and item.temporary == nil, "explicit download keeps it")
    q:cancel(item.id)
    app.library[app:entryKey(e)] = nil
    os.execute("rm -rf " .. dir)
end
-- Translation groups (Mihon's excludedScanlators).
do
    local e = app:entry("stub", { id = "scan1", title = "Groups" }, true)
    e.chapters = { { id = "1", number = 1, scanlator = "A" }, { id = "2", number = 1, scanlator = "B" },
        { id = "3", number = 2, scanlator = "A" }, { id = "4", number = 2, scanlator = "B" } }
    e.read = {}
    check(app:unreadCount(e) == 4, "all groups count")
    app:setScanlatorShown(e, "B", false)
    check(e.mihon.excluded_scanlators[1] == "B", "stored like Mihon")
    check(app:unreadCount(e) == 2, "hidden group not counted")
    check(#app:visibleChapters(e, e.chapters) == 2, "hidden group not listed")
    check(app:nextChapter(e, e.chapters[1]).id == "3", "next chapter skips the hidden group")
    local nxt = app:nextToRead(e)
    check(nxt and nxt.scanlator == "A", "next to read from a shown group")
    app:setScanlatorShown(e, "B", true)
    check(e.mihon.excluded_scanlators == nil and app:unreadCount(e) == 4, "shown again")
    app.library[app:entryKey(e)] = nil
end
print("UI tests passed: " .. checks .. " checks")
os.exit(0)
