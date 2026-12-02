-- Going back must be cheap on an e-reader: the screen under a closed one is
-- shown as it was drawn (no rebuild, no sort, no look-ups of missing files),
-- the cover poller lists the cover folders instead of asking for every
-- missing file, a background cover batch survives navigation, a sync that
-- changed nothing writes nothing, and a save of the whole library is written
-- in slices. Also: MangaDex cover requests (thumbnail URL, User-Agent).
-- Real KOReader widgets, SDL dummy display, a library of 320 manga.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-perf-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp)
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local ffiutil = require("ffi/util")
local sdir = DataStorage:getSettingsDir()
os.remove(sdir .. "/mangalibrary.lua"); os.remove(sdir .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. sdir .. "/mangalibrary-chapters' '" .. sdir .. "/mangalibrary-library' '"
    .. DataStorage:getDataDir() .. "/cache/mangalibrary-covers'")

-- Counters ------------------------------------------------------------------
local C = {}
local function reset()
    C.stat, C.miss, C.listing, C.sort, C.fork, C.kill, C.write = 0, 0, 0, 0, 0, 0, 0
    C.build = {}
end
reset()
local real_attr = lfs.attributes
lfs.attributes = function(...)
    C.stat = C.stat + 1
    local a, b, c = real_attr(...)
    if a == nil then C.miss = C.miss + 1 end
    return a, b, c
end
local real_dir = lfs.dir
lfs.dir = function(...) C.listing = C.listing + 1; return real_dir(...) end
local real_sort = table.sort
table.sort = function(t, f) C.sort = C.sort + 1; return real_sort(t, f) end
local real_open = io.open
io.open = function(path, mode)
    if mode and mode:find("w") and path:find("mangalibrary", 1, true) then C.write = C.write + 1 end
    return real_open(path, mode)
end
-- No real children: the cover worker "runs" until the test says it is done.
local children_done = false
local real_children = { ffiutil.runInSubProcess, ffiutil.isSubProcessDone, ffiutil.terminateSubProcess }
ffiutil.runInSubProcess = function() C.fork = C.fork + 1; return 4000000 + C.fork end
ffiutil.isSubProcessDone = function() return children_done end
ffiutil.terminateSubProcess = function() C.kill = C.kill + 1 end
-- Every screen file loads its own copy of the kit: count builds per screen.
-- sync.lua is replaced by a stand-in (see the sync section).
local fake_sync
local real_dofile = dofile
dofile = function(path)
    if fake_sync and type(path) == "string" and path:match("/sync%.lua$") then return fake_sync end
    local r = real_dofile(path)
    if type(path) == "string" and path:match("ui/kit%.lua$") and type(r) == "table" and r.Screen then
        local rebuild = r.Screen.rebuild
        r.Screen.rebuild = function(self)
            C.build[self.name] = (C.build[self.name] or 0) + 1
            return rebuild(self)
        end
    end
    return r
end

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.prefs.library_sort, app.prefs.library_sort_desc = "alpha", false -- (the default is last read, newest first)
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
app.queue._schedule = function() end
app.queue.start = function() end
app.covers.online = function() return true end

-- Library: 300 manga with a cached cover, 20 (MangaDex) without ---------------
local now = os.time()
local png = assert(io.open(root .. "/resources/koreader.png", "rb")):read("*a")
app.categories[1], app.categories[2] = "Reading", "Later"
local N_COVER, N_MISSING = 300, 20
for i = 1, N_COVER + N_MISSING do
    local missing = i > N_COVER
    local url = missing and ("https://uploads.mangadex.org/covers/m" .. i .. "/c" .. i .. ".jpg")
        or ("https://example.org/covers/" .. i .. ".png")
    local chapters, read = {}, {}
    for c = 1, 30 do
        chapters[c] = { id = "c" .. c, number = c, title = "Chapter " .. c, date_upload = now - (30 - c) * 86400 - i }
        if c <= i % 30 then read["c" .. c] = true end
    end
    -- Titles sort with the missing covers last (not on the first page).
    local entry = app:entry("mangadex", { id = "m" .. i, cover_url = url,
        title = string.format("%s Manga %03d", missing and "Z" or "A", i) }, true)
    entry.chapters, entry.read = chapters, read
    entry.categories = i % 3 == 0 and { "Reading" } or (i % 3 == 1 and { "Later" } or nil)
    app:setFavorite(entry, true)
    if not missing then
        local f = assert(real_open(app.covers.keep_dir .. "/" .. app.covers.key(url) .. ".png", "wb"))
        f:write(png); f:close()
    end
end
app:flush()
app.covers:rescan()

local function settle()
    UIManager:forceRePaint()
    for _ = 1, 3 do UIManager:_checkTasks() end
    UIManager:forceRePaint()
end
local function builds(name) return C.build["mangalibrary_" .. name] or 0 end

-- Opening builds a screen once ------------------------------------------------
settle() -- the plugin's own start-up (main.lua opens the app on the next tick)
app:closeAll()
app.covers.worker, app.covers.backfill_rest = nil, nil
reset()
app:showTab("library")
settle()
local library = app:top()
check(builds("library") == 1, "opening the Library builds it once, got " .. builds("library"))
check(#library.visible > 0 and library.visible[1].cover_path ~= nil, "first page shows cached covers")
check(C.miss <= 4, "showing the library asks for no missing cover files, asked " .. C.miss)
-- The 20 missing covers are fetched by one background batch.
check(C.fork >= 1 and app.covers.worker and app.covers.worker.background, "background batch fills the library")
local worker = app.covers.worker

-- Back from sheets and screens: the grid as it was drawn ------------------------
local function back_from(what, open)
    local ops = library.ops
    open()
    settle()
    check(app:top() ~= library and #app.stack == 2, what .. " opened")
    check(library.ops == ops and #ops > 0, what .. ": the hidden library keeps its drawn page")
    reset()
    app:pop()
    settle()
    check(app:top() == library and not library.closed, "back from " .. what .. " shows the library")
    check(builds("library") == 0, "back from " .. what .. " does not rebuild the library")
    check(library.ops == ops, "back from " .. what .. " shows the kept page")
    check(C.sort == 0, "back from " .. what .. " sorts nothing, sorted " .. C.sort)
    check(C.miss == 0 and C.stat <= 4, "back from " .. what .. " checks no files, did " .. C.stat .. "/" .. C.miss)
    check(C.fork == 0 and C.kill == 0 and app.covers.worker == worker,
        "back from " .. what .. " leaves the cover batch alone")
    check(C.write == 0, "back from " .. what .. " writes nothing")
end
back_from("the sort sheet", function() library:displayOptions() end)
back_from("the download queue", function() app:open("downloads") end)
back_from("settings", function() app:open("options", { kind = "settings" }) end)
back_from("categories", function() app:open("categories") end)
back_from("a manga page", function() app:open("manga", { entry = library.current[1] }) end)
do  -- the kept page takes taps
    local first = library.current[1]
    local hit
    for _, h in ipairs(library.hits) do if h.data and h.data.entry == first then hit = h; break end end
    check(hit ~= nil, "kept page has its tap areas")
    hit.tap(hit.data)
    check(app:top().name == "mangalibrary_manga" and app:top().entry == first, "tap on a kept card opens the manga")
    reset()
    app:pop(); settle()
    check(builds("library") == 0, "and back again without a rebuild")
end

-- A change made meanwhile is shown ----------------------------------------------
do
    local first_before = library.current[1]
    library:displayOptions(); settle()
    app:setPref("library_sort_desc", true) -- what the sheet does
    reset()
    app:pop(); settle()
    check(builds("library") == 1, "a changed sort order rebuilds the library on back")
    check(library.current[1] ~= first_before, "and shows the new order")
    library:displayOptions(); settle()
    app:setPref("library_sort_desc", false)
    app:pop(); settle()
    check(library.current[1] == first_before, "order restored")

    app:open("downloads"); settle()
    first_before.read = {}; app:save(first_before) -- e.g. a download finished, a chapter was read
    reset()
    app:pop(); settle()
    check(builds("library") == 1, "a library change while hidden rebuilds on back")

    -- A redraw request while hidden marks the kept page as stale.
    app:open("downloads"); settle()
    library:refresh()
    reset()
    app:pop(); settle()
    check(builds("library") == 1, "refresh() while hidden rebuilds on back")

    -- Covers that arrived meanwhile are shown.
    app:open("downloads"); settle()
    app.covers.gen = app.covers.gen + 1
    reset()
    app:pop(); settle()
    check(builds("library") == 1, "covers that arrived while hidden rebuild on back")
end

-- Repaints of the same data do not filter and sort again ------------------------
reset()
library:refresh(); library:refresh()
check(builds("library") == 2 and C.sort == 0, "repaint without changes does not sort, sorted " .. C.sort)
check(C.miss == 0, "repaint asks for no missing files")
library:goPage(2); settle()
check(C.miss == 0, "page turn asks for no missing files, asked " .. C.miss)
library:goPage(1); settle()

-- Other tabs keep their page too ---------------------------------------------------
for _, tab in ipairs({ "more", "updates", "history" }) do
    app:showTab(tab); settle()
    local screen = app:top()
    reset()
    app:open("downloads"); settle()
    check(builds("downloads") == 1, "download queue from " .. tab .. " is built once")
    reset()
    app:pop(); settle()
    check(app:top() == screen and (C.build[screen.name] or 0) == 0, "back to " .. tab .. " does not rebuild it")
    check(C.miss == 0, "back to " .. tab .. " asks for no missing files")
end

-- The cover poller --------------------------------------------------------------
app:showTab("library"); settle()
library = app:top()
do
    app.covers:stop(); app.covers.worker = nil; app.covers.backfill_rest = nil
    local missing = app:missingCovers(30)
    check(#missing == N_MISSING, "backfill offers the " .. N_MISSING .. " missing covers, got " .. #missing)
    reset()
    check(app.covers:start(missing, true) and C.fork >= 1, "batch started")
    local w = app.covers.worker
    UIManager:unschedule(w.poll)
    reset()
    app.covers:_poll()
    UIManager:unschedule(w.poll)
    check(C.miss == 0, "a poll tick asks for no missing files, asked " .. C.miss)
    check(C.listing == 2 and C.stat <= 4, "a poll tick lists the two cover folders, " .. C.listing .. "/" .. C.stat)
    -- Asking for covers that are all there keeps the batch running...
    reset()
    app.covers:start(library.visible)
    check(app.covers.worker == w and C.kill == 0 and C.fork == 0 and not app.covers.pending,
        "a page with all covers cached does not stop the background batch")
    -- ...and so does asking twice for what is being fetched.
    app.covers:stop(); app.covers.worker = nil
    reset()
    local page = { missing[1], missing[2] }
    app.covers:start(page)
    local forks = C.fork
    local w2 = app.covers.worker
    app.covers:start({ missing[1], missing[2] })
    check(app.covers.worker == w2 and C.fork == forks and C.kill == 0, "the same request twice starts one worker")
    -- A cover the child saved is found by the next tick.
    local url = missing[1].cover_url
    local f = assert(real_open(app.covers.keep_dir .. "/" .. app.covers.key(url) .. ".png", "wb"))
    f:write(png); f:close()
    UIManager:unschedule(w2.poll)
    local gen = app.covers.gen
    app.covers:_poll()
    UIManager:unschedule(w2.poll)
    check(missing[1].cover_path and app.covers:realPath(url) == missing[1].cover_path, "saved cover is published")
    check(app.covers.gen == gen + 1, "arrived covers are counted")
    -- Files removed behind the cache's back ("Clear cover cache") are noticed.
    children_done = true
    app.covers.backfill_rest = os.time() + 1000 -- no follow-up batch here
    app.covers:_poll()
    check(app.covers.worker == nil, "batch done")
    os.remove(missing[1].cover_path)
    lfs.touch(app.covers.keep_dir, os.time() + 5)
    app.covers:start({})
    check(app.covers:realPath(url) == nil, "a removed cover is noticed")
    children_done = false
    app.covers:stop(); app.covers.worker = nil
end

-- MangaDex covers ------------------------------------------------------------------
do
    local Cache = real_dofile(root .. "/plugins/mangalibrary.koplugin/covercache.lua")
    local original = "https://uploads.mangadex.org/covers/0a1b2c3d-0000-4000-8000-000000000001/aa11bb22-0000-4000-8000-000000000002.jpg"
    local urls, headers = Cache.request(original)
    check(#urls == 2 and urls[1] == original .. ".512.jpg" and urls[2] == original,
        "MangaDex original cover: the 512 px thumbnail first, the original as fallback")
    check(headers["User-Agent"] == Cache.MANGADEX_UA and not headers["User-Agent"]:find("Mozilla"),
        "MangaDex gets a non-browser User-Agent")
    urls, headers = Cache.request(original .. ".512.jpg")
    check(#urls == 1 and urls[1] == original .. ".512.jpg" and headers["User-Agent"] == Cache.MANGADEX_UA,
        "a MangaDex thumbnail URL is used as it is")
    urls = Cache.request((original:gsub("%.jpg$", ".png")))
    check(urls[1]:match("%.png%.512%.jpg$"), "png originals have a jpg thumbnail too")
    urls, headers = Cache.request(original, { ["User-Agent"] = "Mine/1", Referer = "https://example.org/" })
    check(headers["User-Agent"] == "Mine/1" and headers.Referer == "https://example.org/", "given headers win")
    local given = { Authorization = "Basic eA==" }
    urls, headers = Cache.request("https://example.org/api/v1/manga/7/thumbnail", given)
    check(#urls == 1 and headers == given, "other hosts: URL and headers untouched")
    urls, headers = Cache.request("https://notmangadex.org/covers/a/b.jpg")
    check(#urls == 1 and headers == nil, "host is matched exactly")

    -- The worker (a real child here) sends them; the cover is stored under
    -- the manga's own URL, so nothing in the library changes.
    local fake_children = { ffiutil.runInSubProcess, ffiutil.isSubProcessDone, ffiutil.terminateSubProcess }
    ffiutil.runInSubProcess, ffiutil.isSubProcessDone, ffiutil.terminateSubProcess = unpack(real_children)
    local util = ffiutil
    local dir = tmp .. "/md-covers"
    local log = tmp .. "/md-requests.txt"
    local cache = Cache.new(dir, function() end, function()
        return { download = function(_, url, path, h)
            local f = real_open(log, "a")
            f:write(url, "\t", tostring(h and h["User-Agent"]), "\n"); f:close()
            if url:find("mangadex", 1, true) and not url:match("%.512%.jpg$") then
                error("HTTP 404 from uploads.mangadex.org")
            end
            local out = real_open(path, "wb"); out:write(png); out:close()
        end }
    end)
    local item = { cover_url = original, cover_keep = true }
    local plain = { cover_url = "https://example.org/x.png", cover_keep = true }
    check(cache:start({ item, plain }), "worker started")
    local deadline = os.time() + 10
    while cache.worker and os.time() <= deadline do
        util.usleep(100000)
        UIManager:unschedule(cache.worker.poll)
        cache:_poll()
    end
    check(cache.worker == nil and item.cover_path, "MangaDex cover fetched")
    check(item.cover_path == dir .. "/keep/" .. Cache.key(original) .. ".png", "stored under the original URL's name")
    local requested = real_open(log):read("*a")
    check(requested:find(original .. ".512.jpg\t" .. Cache.MANGADEX_UA, 1, true), "thumbnail requested with the MangaDex User-Agent")
    check(not requested:find(original .. "\t", 1, true), "the original is not downloaded when the thumbnail works")
    check(requested:find("https://example.org/x.png\tnil", 1, true), "other covers keep the default User-Agent")
    check(not cache.failed[original], "not marked as failed")
    -- No thumbnail on the server: the original is fetched instead.
    local old_cover = "https://uploads.mangadex.org/covers/0a1b2c3d-0000-4000-8000-000000000009/old.jpg"
    local cache2 = Cache.new(tmp .. "/md-covers-2", function() end, function()
        return { download = function(_, url, path)
            if url:match("%.512%.jpg$") then error("HTTP 404 from uploads.mangadex.org") end
            local out = real_open(path, "wb"); out:write(png); out:close()
        end }
    end)
    local old_item = { cover_url = old_cover }
    check(cache2:start({ old_item }), "worker started")
    deadline = os.time() + 10
    while cache2.worker and os.time() <= deadline do
        util.usleep(100000)
        UIManager:unschedule(cache2.worker.poll)
        cache2:_poll()
    end
    check(old_item.cover_path and not cache2.failed[old_cover], "the original is the fallback when there is no thumbnail")
    ffiutil.runInSubProcess, ffiutil.isSubProcessDone, ffiutil.terminateSubProcess = unpack(fake_children)
end

-- A sync reports only what it changed ----------------------------------------------
do
    local App = getmetatable(app)
    local lib = {}
    for i = 1, 5 do
        lib["s:" .. i] = { source = "s", manga = { id = tostring(i), title = "T" .. i }, favorite = true,
            read = { a = true }, chapters = { { id = "a", number = 1 }, { id = "b", number = 2 } } }
    end
    local snap = App.syncSnapshot(lib)
    local d = App.syncDiff(lib, snap)
    check(next(d.changed) == nil and #d.removed == 0, "an untouched library has no changes")
    lib["s:2"].manga.title = "Renamed"
    lib["s:3"].chapters[3] = { id = "c", number = 3 }
    lib["s:4"] = nil
    lib["s:9"] = { source = "s", manga = { id = "9" }, favorite = true }
    d = App.syncDiff(lib, snap)
    local n = 0
    for _ in pairs(d.changed) do n = n + 1 end
    check(n == 3 and d.changed["s:2"] and d.changed["s:3"] and d.changed["s:9"], "changed and new manga are reported")
    check(#d.removed == 1 and d.removed[1] == "s:4", "removed manga are reported")
    check(d.same_chapters["s:2"] and not d.same_chapters["s:3"] and not d.same_chapters["s:9"],
        "an unchanged chapter list is flagged")

    -- App:syncNow with a stand-in for sync.lua (the job runs in this process).
    app.covers.start = function() return true end
    app.settings:saveSetting("syncyomi", { url = "https://example.org", api_key = "test" })
    app:flush()
    local mutate = function() end
    fake_sync = { new = function(_, cfg)
        return { state = cfg.state, syncNow = function(_, library, categories)
            mutate(library)
            return library, categories, {}
        end }
    end }
    app.job = function(_, fn, on_done) on_done(fn({})) end
    local reasons = {}
    local notify = app.notifyTop
    app.notifyTop = function(self, reason) reasons[#reasons + 1] = reason; return notify(self, reason) end
    local function sync()
        reasons = {}
        local err = "not called"
        app:syncNow(function(e) err = e end, { silent = true })
        check(err == nil, "sync ran: " .. tostring(err))
        reset()
        app:flush()
    end
    app:showTab("library"); settle()
    library = app:top()
    sync()
    check(C.write <= 1, "a sync that changed nothing writes only the settings file, wrote " .. C.write)
    check(#reasons == 1 and reasons[1] == "sync_idle", "and says so")
    reset()
    app:notifyTop("sync_idle"); app:notifyTop("sync_progress")
    check(builds("library") == 0, "the library is not redrawn for a sync that changed nothing")
    -- One manga changed on the server: its file and nothing else.
    local entry = app.library["mangadex:m7"]
    local chapters = entry.chapters
    mutate = function(l) l["mangadex:m7"].manga.title = "A Manga 007 (synced)" end
    sync()
    check(C.write == 2, "a sync that changed one manga writes its file and the settings, wrote " .. C.write)
    check(reasons[1] == "sync", "and redraws")
    check(entry.chapters == chapters and app.chapters_saved["mangadex:m7"] == chapters, "its chapter list is not written again")
    local saved = real_open(sdir .. "/mangalibrary-library/" .. require("ffi/sha2").md5("mangadex:m7") .. ".lua"):read("*a")
    check(saved:find("A Manga 007 (synced)", 1, true), "the change is on disk")
    -- A manga removed on the server leaves the library and the disk.
    mutate = function(l) l["mangadex:m8"] = nil end
    sync()
    check(app.library["mangadex:m8"] == nil, "removed manga is gone")
    check(real_attr(sdir .. "/mangalibrary-library/" .. require("ffi/sha2").md5("mangadex:m8") .. ".lua") == nil,
        "and its file too")
    -- The partial form of applySynced keeps a chapter list that did not change.
    local e9 = app.library["mangadex:m9"]
    local ch9 = e9.chapters
    local incoming = { source = "mangadex", manga = { id = "m9", title = "Nine" }, favorite = true,
        chapters = { { id = "c1", number = 1 } }, read = {} }
    local touched = app:applySynced({ ["mangadex:m9"] = {} }, { ["mangadex:m9"] = incoming },
        { removed = {}, same_chapters = { ["mangadex:m9"] = true } })
    check(e9.chapters == ch9 and e9.manga.title == "Nine" and #touched == 1, "same_chapters keeps the list in memory")
    app:applySynced({ ["mangadex:m9"] = {} }, { ["mangadex:m9"] = incoming })
    check(e9.chapters == incoming.chapters, "a changed list replaces it")
    e9.chapters = ch9
    app.notifyTop = notify
    fake_sync = nil
end

-- Saving the whole library does not block: slices -----------------------------------
do
    local App = getmetatable(app)
    app:flush()
    for _, entry in pairs(app.library) do entry.touched_by_test = true end
    app:save() -- unknown change: every manga
    check(app.dirty and app.save_scheduled, "save scheduled")
    local slice = App.FLUSH_SLICE_SECONDS
    App.FLUSH_SLICE_SECONDS = 0 -- one manga per slice
    local total = 0
    for _ in pairs(app.library) do total = total + 1 end
    reset()
    app:_flushSlice()
    check(C.write == 1 and app.dirty and app.flush_work, "one slice writes part of the library, wrote " .. C.write)
    for _ = 1, 9 do app:_flushSlice() end
    check(C.write == 10 and app.dirty, "ten slices, ten manga")
    -- A change while the slices run is not lost.
    local late = app.library["mangadex:m20"]
    late.late_change = true
    app:save(late)
    -- FlushSettings (suspend, exit) finishes everything at once.
    app:flush()
    check(not app.dirty and not app.flush_work, "flush() finishes the rest")
    check(C.write >= total, "every manga written, " .. C.write .. " of " .. total)
    local text = real_open(sdir .. "/mangalibrary-library/" .. require("ffi/sha2").md5("mangadex:m20") .. ".lua"):read("*a")
    check(text:find("late_change", 1, true) and text:find("touched_by_test", 1, true), "late change is on disk")
    -- The sliced path alone also finishes and writes settings last.
    for _, entry in pairs(app.library) do entry.touched_by_test = nil end
    app:save()
    reset()
    local n = 0
    while app.save_scheduled and n < 5000 do app:_flushSlice(); n = n + 1 end
    check(not app.dirty and n >= total and n < total + 5, "slices finish the save, " .. n .. " slices")
    reset()
    app:save(late); app:flush()
    check(C.write == 0, "nothing left to write")
    App.FLUSH_SLICE_SECONDS = slice
end

print("Back/perf tests passed: " .. checks .. " checks")
os.exit(0)
