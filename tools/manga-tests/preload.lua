-- Preloading the next chapters while reading: how many (by length), what
-- they are afterwards (downloads with a day to go), when nothing is
-- preloaded, and what happens when the reader leaves the manga.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-preload-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga " .. tmp .. "/proc/self")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters' '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
local App = getmetatable(app)
local Memory = dofile(root .. "/plugins/mangalibrary.koplugin/memory.lua")
local Queue = dofile(root .. "/plugins/mangalibrary.koplugin/queue.lua")
local Storage = dofile(root .. "/plugins/mangalibrary.koplugin/storage.lua")
app.settings:saveSetting("download_dir", tmp .. "/Manga")
app.isOnline = function() return true end
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
local function write(path, text) local f = assert(io.open(path, "w")); f:write(text); f:close() end
-- Memory as this test says it is.
Memory.proc = tmp .. "/proc"
write(tmp .. "/proc/self/statm", "40000 25600 3000 100 0 20000 0\n")
local function available(mb)
    write(tmp .. "/proc/meminfo", "MemTotal: 253952 kB\nMemFree: 5000 kB\nMemAvailable: " .. mb * 1024 .. " kB\n")
end
available(120)
local real_space = Storage.space
Storage.space = function() return { total = 8 * 1024 ^ 3, free = 4 * 1024 ^ 3 } end

-- The rule.
check(App.preloadCount(3) == 3 and App.preloadCount(9) == 3, "under 10 pages: the next 3")
check(App.preloadCount(10) == 2 and App.preloadCount(19) == 2, "under 20 pages: the next 2")
check(App.preloadCount(20) == 1 and App.preloadCount(80) == 1, "up to 80 pages: the next 1")
check(App.preloadCount(81) == 0 and App.preloadCount(200) == 0, "over 80 pages: none")
check(App.preloadCount(nil) == 0 and App.preloadCount(0) == 0, "unknown length: none")

-- A source whose downloads are held back until the test lets them go.
local gate = tmp .. "/go"
local source = { id = "src", name = "Source", chapters = function() return {} end,
    pages = function(_, _, chapter) return { { url = "https://example.org/" .. chapter.id } } end }
app.sources.src = source
app.queue.download = { run = function(_, _, manga, chapter, _, dir, callback)
    local socket = require("socket")
    callback(0, 12, "Downloading page 1")
    while not lfs.attributes(gate, "mode") do socket.sleep(0.05) end
    callback(12, 12, "Page saved")
    local path = dir .. "/" .. manga.id .. "-" .. chapter.id .. ".cbz"
    local f = assert(io.open(path, "wb")); f:write("CBZ"); f:close()
    return path
end }
app.queue.http_factory = function() return {} end
app.queue.started = false -- nothing downloads until the test starts the queue
local function manga(id, pages_of)
    local entry = app:entry("src", { id = id, title = "Manga " .. id })
    local chapters = {}
    for n = 1, 8 do chapters[n] = { id = "c" .. n, title = "Chapter " .. n, number = n, page_count = pages_of(n) } end
    entry.chapters = chapters
    app:setFavorite(entry, true)
    return entry, chapters
end
local function preloads(entry)
    local ids = {}
    for _, item in ipairs(app.queue:list()) do
        if item.preload and tostring(item.manga.id) == tostring(entry.manga.id)
            and (item.status == "queued" or item.status == "downloading") then ids[#ids + 1] = item.chapter.id end
    end
    table.sort(ids)
    return table.concat(ids, ",")
end
local start = app.queue.start
app.queue.start = function() end

-- Page counts from the server.
local short, short_chapters = manga("short", function() return 6 end)
check(app:preloadNext(short, short_chapters[2], 6) == 3 and preloads(short) == "c3,c4,c5", "6-page chapters: 3 ahead, got " .. preloads(short))
check(app:preloadNext(short, short_chapters[2], 6) == 0 and preloads(short) == "c3,c4,c5", "asked again: nothing twice")
local medium, medium_chapters = manga("medium", function() return 15 end)
check(app:preloadNext(medium, medium_chapters[1], 15) == 2 and preloads(medium) == "c2,c3", "15 pages: 2 ahead")
local long, long_chapters = manga("long", function() return 45 end)
check(app:preloadNext(long, long_chapters[1], 45) == 1 and preloads(long) == "c2", "45 pages: 1 ahead")
local volumes, volume_chapters = manga("volumes", function() return 190 end)
check(app:preloadNext(volumes, volume_chapters[1], 190) == 0 and preloads(volumes) == "", "volumes: nothing")
-- The next chapter's own length decides, not the open one's.
local mixed, mixed_chapters = manga("mixed", function(n) return n == 2 and 150 or 8 end)
check(app:preloadNext(mixed, mixed_chapters[1], 8) == 0 and preloads(mixed) == "", "a volume comes next: nothing")
check(app:preloadNext(mixed, mixed_chapters[2], 150) == 3 and preloads(mixed) == "c3,c4,c5", "short chapters after a volume: 3")
local stop, stop_chapters = manga("stop", function(n) return n == 4 and 120 or 8 end)
check(app:preloadNext(stop, stop_chapters[1], 8) == 2 and preloads(stop) == "c2,c3", "stops before a volume among the next ones")
-- No page counts from the server: the open chapter's length is used.
local plain, plain_chapters = manga("plain", function() return nil end)
check(app:preloadNext(plain, plain_chapters[1], 17) == 2 and preloads(plain) == "c2,c3", "no counts: the open chapter's 17 pages give 2")
local plain2, plain2_chapters = manga("plain2", function() return nil end)
check(app:preloadNext(plain2, plain2_chapters[1], 120) == 0 and app:preloadNext(plain2, plain2_chapters[1], nil) == 0,
    "no counts and a long or unknown open chapter: nothing")
-- The end of the manga, chapters that are there, hidden scanlators.
check(app:preloadNext(short, short_chapters[8], 6) == 0, "after the last chapter: nothing")
local have, have_chapters = manga("have", function() return 6 end)
write(tmp .. "/Manga/have-c2.cbz", "CBZ")
have.downloads = { c2 = { path = tmp .. "/Manga/have-c2.cbz" } }
check(app:preloadNext(have, have_chapters[1], 6) == 2 and preloads(have) == "c3,c4", "a chapter already downloaded counts as one of the three")

-- Jumping elsewhere in the manga: what is no longer next leaves the queue.
check(app:preloadNext(short, short_chapters[6], 6) == 2 and preloads(short) == "c7,c8", "after a jump: " .. preloads(short))

-- When it does not happen: nothing on screen, the reason in the log.
local logger = require("logger")
local logged = {}
local info = logger.info
logger.info = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
    logged[#logged + 1] = table.concat(parts, " ")
    return info(...)
end
local function last_log() return logged[#logged] or "" end
local said = {}
local message, toast = app.message, app.toast
app.message = function(_, text) said[#said + 1] = text end
app.toast = function(_, text) said[#said + 1] = text end
local quiet, quiet_chapters = manga("quiet", function() return 6 end)
local function skipped(why_pattern, msg)
    local n, why = app:preloadNext(quiet, quiet_chapters[1], 6)
    check(n == 0 and why and why:find(why_pattern), msg .. ": " .. tostring(why))
    check(last_log():find("preload after Chapter 1: nothing queued, " .. why_pattern), msg .. ", logged: " .. last_log())
end
app:setPref("download_ahead", 0)
skipped("switched off", "switched off")
app:setPref("download_ahead", "auto")
app.isOnline = function() return false end
skipped("offline", "offline: never asks for Wi-Fi")
app.isOnline = function() return true end
available(30)
skipped("memory is short", "little memory: nothing")
available(120)
Storage.space = function() return { total = 8 * 1024 ^ 3, free = 100 * 1024 ^ 2 } end
skipped("storage is nearly full", "storage nearly full: nothing")
Storage.space = function() return { total = 8 * 1024 ^ 3, free = 4 * 1024 ^ 3 } end
app.queue:pause()
skipped("downloads are paused", "paused downloads: nothing")
app.queue:resume()
check(preloads(quiet) == "", "and nothing was queued")
-- A manga whose source is gone (here: a WeebCentral manga from before).
local gone = app:entry("weebcentral", { id = "gone", title = "Gone Manga" }, true)
gone.chapters = { { id = "g1", title = "Chapter 1", number = 1, page_count = 6 }, { id = "g2", title = "Chapter 2", number = 2, page_count = 6 } }
local n, why = app:preloadNext(gone, gone.chapters[1], 6)
check(n == 0 and why:find("source not available", 1, true), "source gone: nothing, " .. tostring(why))
check(last_log():find("source not available (weebcentral)", 1, true), "source gone: logged " .. last_log())
n, why = app:preloadNext(short, short_chapters[8], 6)
check(n == 0 and why == "this is the last chapter" and last_log():find("last chapter", 1, true), "last chapter: logged")
n, why = app:preloadNext(volumes, volume_chapters[1], 190)
check(n == 0 and why:find("long (190 pages)", 1, true), "a long next chapter: logged " .. tostring(why))
check(#said == 0, "nothing said on screen: " .. tostring(said[1]))
app.message, app.toast = message, toast
-- It starts: logged too.
local started, started_chapters = manga("started", function() return 30 end)
check(app:preloadNext(started, started_chapters[3], 30) == 1 and last_log():find("preloading 1 chapter(s) after Chapter 3", 1, true),
    "queued: logged " .. last_log())
-- A next chapter whose earlier download failed is tried again.
local failed, failed_chapters = manga("failed", function() return 30 end)
local old = app.queue:enqueue(source, failed.manga, failed_chapters[2])
old.status, old.error = "failed", "HTTP 502"
check(app:preloadNext(failed, failed_chapters[1], 30) == 1 and old.status == "queued", "a failed download is tried again")
-- Opened and left again: the chapter right after stays queued, the rest go.
local left, left_chapters = manga("left", function() return 6 end)
check(app:preloadNext(left, left_chapters[1], 6) == 3 and preloads(left) == "c2,c3,c4", "3 ahead")
check(app:cancelPreloads(left, "c1") == 2 and preloads(left) == "c2", "left the manga: the next chapter still comes")
check(app:cancelPreloads(left) == 1 and preloads(left) == "", "dropped without keep_after")
for i = #app.queue.items, 1, -1 do
    local item = app.queue.items[i]
    if item.manga.id == "started" or item.manga.id == "failed" then table.remove(app.queue.items, i) end
end
logger.info = info

-- A download the reader asks for takes a preload over; it then stays.
local job = app.queue:enqueue(source, long.manga, long_chapters[2])
check(job.preload == nil and preloads(long) == "", "an explicit download is no preload any more")
-- Reading a preloading chapter online keeps it a preload.
job = app.queue:enqueue(source, medium.manga, medium_chapters[2], { temporary = true })
check(job.preload == true, "opened for reading: still a preload")

-- Leaving the manga drops its preloads, not other manga's, not downloads.
check(app:cancelPreloads(medium) == 2 and preloads(medium) == "", "left the manga: its preloads are gone")
check(preloads(short) == "c7,c8" and app.queue:list()[1] ~= nil, "others stay")
local explicit = false
for _, item in ipairs(app.queue:list()) do
    if item.manga.id == "long" and item.chapter.id == "c2" and item.status == "queued" then explicit = true end
end
check(explicit, "a download the reader asked for is not dropped")

-- Downloading: preloads wait while memory is short, other chapters do not.
for i = #app.queue.items, 1, -1 do table.remove(app.queue.items, i) end
local wait, wait_chapters = manga("wait", function() return 6 end)
app:preloadNext(wait, wait_chapters[1], 6)
app.queue.start = start
available(30)
app.queue:start()
local keepalive = require("ui/widget/infomessage"):new{ text = "preload test" }
UIManager:show(keepalive)
local stage, deadline = 1, os.time() + 30
local kept_item
local function step()
    local items = app.queue:list()
    if os.time() > deadline then error("preload test timed out at stage " .. stage) end
    if stage == 1 then
        -- Give the queue a moment: nothing may start.
        stage = 2
        return UIManager:scheduleIn(1, step)
    elseif stage == 2 then
        check(app.queue.worker == nil and preloads(wait) == "c2,c3,c4", "little memory: the preloads wait")
        kept_item = app.queue:enqueue(source, wait.manga, wait_chapters[8])
        stage = 3
    elseif stage == 3 and kept_item.status == "downloading" then
        check(true, "a chapter the reader asked for downloads all the same")
        available(120)
        write(gate, "go")
        stage = 4
    elseif stage == 4 then
        local done = 0
        for _, item in ipairs(items) do if item.status == "done" then done = done + 1 end end
        if done == 4 then
            UIManager:close(keepalive)
            return UIManager:quit()
        end
        -- The retry timer of held preloads is 30 s; nudge the queue instead.
        app.queue:_schedule()
    end
    UIManager:scheduleIn(0.2, step)
end
UIManager:scheduleIn(0.2, step)
UIManager:run()

-- What a preloaded chapter is afterwards.
local record = wait.downloads.c2
check(record and record.preloaded == true and record.temporary == nil and record.pages == 12, "a preloaded chapter's record")
check(app:isDownloaded(wait, "c2") and app:isKept(wait, "c2") and app:downloadedCount(wait) == 4,
    "it counts as a download")
check(record.path:sub(1, #tmp + 7) == tmp .. "/Manga/", "in the folder chosen for downloads: " .. record.path)
local week = record.expires - os.time()
check(week > 6 * 86400 and week <= 7 * 86400, "unread, it stays a week")
check(wait.downloads.c8.preloaded == nil and wait.downloads.c8.expires == nil, "a chapter the reader downloaded has no end")
app:markRead(wait, { "c2" }, true)
local day = record.expires - os.time()
check(day > 23 * 3600 and day <= 24 * 3600, "read, it stays one more day")
-- Its day is over: the file and the record go; others stay.
record.expires = os.time() - 10
local path = record.path
app:pruneTemporary()
check(wait.downloads.c2 == nil and lfs.attributes(path, "mode") == nil, "removed when its day is over")
check(app:isDownloaded(wait, "c3") and app:isDownloaded(wait, "c8"), "the others are still there")
-- Downloading it for good keeps it.
check(app:keepDownload(wait, "c3") and wait.downloads.c3.preloaded == nil and wait.downloads.c3.expires == nil,
    "kept by the reader: a download without an end")
Storage.space = real_space
print("preload: " .. checks .. " checks passed")
