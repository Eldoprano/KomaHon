-- A full storage while downloading (download.lua, queue.lua): the chapter
-- stops before it takes the last 50 MB, a write that fails with "No space
-- left" leaves no .part files and keeps the verified pages, the chapter
-- resumes from them, a finished CBZ is never touched, and the queue pauses
-- with the chapter waiting and says so once. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-storage-full-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/Manga")
G_reader_settings = require("luasettings"):open(TMP .. "/global.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local lfs = require("libs/libkoreader-lfs")
local LuaSettings = require("luasettings")
local PLUGIN = root .. "/plugins/mangalibrary.koplugin/"
local Download = dofile(PLUGIN .. "download.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local MB = 1024 * 1024
local function files(path, pattern, found)
    found = found or {}
    for name in lfs.dir(path) do
        if name ~= "." and name ~= ".." then
            local full = path .. "/" .. name
            if lfs.attributes(full, "mode") == "directory" then files(full, pattern, found)
            elseif name:match(pattern) then found[#found + 1] = full end
        end
    end
    return found
end
local function read(path)
    local f = io.open(path, "rb"); if not f then return nil end
    local d = f:read("*a"); f:close(); return d
end

-- A 300 KB JPEG-looking page.
local jpeg = "\255\216\255\224" .. string.rep("x", 300 * 1024) .. "\255\217"
local http = { calls = 0, fail_on = nil }
function http:download(url, path)
    self.calls = self.calls + 1
    local f = assert(io.open(path, "wb"))
    if self.fail_on and url:find(self.fail_on, 1, true) then
        -- What a full disk does: part of the file gets out, then the error.
        f:write(jpeg:sub(1, 1000)); f:close()
        error("Cannot write " .. path .. ": No space left on device", 0)
    end
    assert(f:write(jpeg)); assert(f:close())
    return "image/jpeg"
end
local pages = {}
for i = 1, 3 do pages[i] = { url = "https://example.test/" .. i .. ".jpg" } end
local manga = { id = "m1", title = "Full" }
local chapter = { id = "c1", title = "Chapter 1", number = 1 }
local free = 4096 * MB
Download.free_space = function() return free end

-- Check strings.
check(Download.isStorageFull("Page 2: write failed: No space left on device") and Download.isStorageFull("ENOSPC")
    and not Download.isStorageFull("HTTP 404"), "storage-full errors are recognised")
check(Download.fullMessage(12 * MB + 5) == "Storage is full (12 MB free)", "message: " .. Download.fullMessage(12 * MB + 5))

-- A finished chapter of another manga, which nothing here may touch.
local good = Download.run(http, "src", { id = "m0", title = "Good" }, { id = "g1", title = "Done" }, { pages[1] }, TMP .. "/Manga")
local good_bytes = read(good)
check(good_bytes and #good_bytes > 300 * 1024, "a good CBZ exists")

-- 1. Less than the reserve free: nothing starts, nothing is created.
free = 30 * MB
http.calls = 0
local ok, err = pcall(Download.run, http, "src", manga, chapter, pages, TMP .. "/Manga")
check(not ok and err == "Storage is full (30 MB free)", "stops before starting: " .. tostring(err))
check(http.calls == 0 and #files(TMP .. "/Manga", "^%.?.*%.pages$") == 0, "no request, no working folder")
-- An existing chapter still opens with a full storage.
check(Download.run(http, "src", { id = "m0", title = "Good" }, { id = "g1", title = "Done" }, { pages[1] }, TMP .. "/Manga") == good,
    "a downloaded chapter is returned as is")

-- 2. The disk fills while page 2 is written.
free = 4096 * MB
http.fail_on = "/2.jpg"
ok, err = pcall(Download.run, http, "src", manga, chapter, pages, TMP .. "/Manga")
check(not ok and Download.isStorageFull(err) and err:find("^Storage is full"), "write failure is a storage-full error: " .. tostring(err))
check(#files(TMP .. "/Manga", "%.part$") == 0, "no .part files left")
check(#files(TMP .. "/Manga", "^0001%.ok$") == 1 and #files(TMP .. "/Manga", "^0001$") == 1, "page 1 verified and kept")
check(#files(TMP .. "/Manga", "^0002") == 0, "nothing of page 2 left")
check(read(good) == good_bytes, "the finished CBZ is untouched")

-- 3. A page download that ends with free space below the reserve (the
-- server's error says nothing about space) also counts as full.
http.fail_on = nil
local real_download = http.download
http.download = function(self, url, path)
    if url:find("/2.jpg", 1, true) then free = 20 * MB; error("connection reset", 0) end
    return real_download(self, url, path)
end
ok, err = pcall(Download.run, http, "src", manga, chapter, pages, TMP .. "/Manga")
check(not ok and err == "Storage is full (20 MB free)", "low space after a failure: " .. tostring(err))
http.download = real_download

-- 4. Room for the pages but not for the archive (a second copy of them).
free = Download.RESERVE_BYTES + 512 * 1024
local before = http.calls
ok, err = pcall(Download.run, http, "src", manga, chapter, pages, TMP .. "/Manga")
check(not ok and Download.isStorageFull(err), "no room for the CBZ: " .. tostring(err))
check(#files(TMP .. "/Manga", "%.part$") == 0 and #files(TMP .. "/Manga", "%.ok$") == 3, "all three pages kept, no .part")
check(http.calls - before == 2, "page 1 was resumed, not downloaded again")

-- 5. Room again: the chapter finishes from the saved pages.
free = 4096 * MB
before = http.calls
local path = Download.run(http, "src", manga, chapter, pages, TMP .. "/Manga")
check(path and lfs.attributes(path, "mode") == "file", "chapter finished after space was freed")
check(http.calls == before, "every page came from the saved ones")
check(#files(TMP .. "/Manga", "%.ok$") == 0 and #files(TMP .. "/Manga", "%.part$") == 0, "checkpoints cleared")
check(read(good) == good_bytes, "the finished CBZ is still untouched")

-- Queue ----------------------------------------------------------------------
local Queue = dofile(PLUGIN .. "queue.lua")
local settings = LuaSettings:open(TMP .. "/queue.lua")
local library = {}
local source = { id = "src", pages = function() return pages end }
local queue_free = 10 * MB
local mock = { run = function() error("must not run") end,
    free_space = function() return queue_free end }
local told = {}
local queue = Queue.new{ settings = settings, library = library, sources = { src = source }, download = mock,
    http_factory = function() return {} end, root = function() return TMP .. "/Manga" end }
queue.on_storage_full = function(f, item) told[#told + 1] = { free = f, item = item } end
queue._schedule = function() end
local spawned = 0
local real_spawn = queue._spawn
queue._spawn = function() spawned = spawned + 1 end
local item = queue:enqueue(source, manga, { id = "c2", title = "Chapter 2", number = 2 })
queue:_next()
check(spawned == 0, "no worker started on a full storage")
check(item.status == "queued" and item.message == "Paused: storage is full", "chapter waits: " .. tostring(item.message))
check(queue:isPaused() and queue.storage_full and settings:readSetting("download_paused") == true, "queue paused")
check(#told == 1 and told[1].free == 10 * MB and told[1].item == item, "told once, with the free space")
queue:_next()
check(#told == 1 and spawned == 0, "a paused queue says nothing more")

-- Resumed with room: the chapter starts.
queue_free = 4096 * MB
queue:resume()
check(not queue.storage_full and not queue:isPaused(), "resume clears the pause")
queue:_next()
check(spawned == 1, "chapter starts once there is room")
queue._spawn = real_spawn

-- A worker that stopped because the disk filled.
local ffiutil = require("ffi/util")
local real_done = ffiutil.isSubProcessDone
ffiutil.isSubProcessDone = function() return true end
local function finished_worker(result, free_after)
    queue_free = free_after
    item.status, item.message = "downloading", "Page 2"
    local base = TMP .. "/worker-" .. tostring(#told)
    local f = assert(io.open(base .. ".result", "wb")); f:write(result); f:close()
    queue.worker = { item = item, pid = -1, progress = base .. ".progress", result = base .. ".result", started = os.time() }
    queue.paused, queue.storage_full = false, nil
    require("ui/uimanager"):preventStandby() -- as _spawn does
    queue:_poll()
end
finished_worker("ERR\nStorage is full (40 MB free)", 40 * MB)
check(item.status == "queued" and item.message == "Paused: storage is full" and not item.error, "full worker: chapter waits")
check(queue:isPaused() and #told == 2 and told[2].free == 40 * MB, "full worker: paused, told")
check(lfs.attributes(TMP .. "/worker-1.result", "mode") == nil, "worker files removed")
-- The worker could not even write its result, and the storage is full.
finished_worker("", 1 * MB)
check(item.status == "queued" and #told == 3, "no result on a full storage: still a pause, not a failure")
-- An ordinary failure with room left stays a failure.
finished_worker("ERR\nPage 2: HTTP 404", 4096 * MB)
check(item.status == "failed" and item.error:find("HTTP 404", 1, true) and #told == 3 and not queue:isPaused(),
    "other errors fail the chapter as before")
ffiutil.isSubProcessDone = real_done

os.execute("rm -rf " .. TMP)
print("Storage full tests passed: " .. checks .. " checks")
os.exit(0)
