-- Application core: one instance per KOReader process (plugins are re-created
-- for each FileManager/ReaderUI, the app is not). Owns library state, sources,
-- the download queue, covers, background jobs and screen navigation.
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local sha2 = require("ffi/sha2")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local HTTP = dofile(HERE .. "http.lua")
local Async = dofile(HERE .. "async.lua")
local CoverCache = dofile(HERE .. "covercache.lua")
local ColdStore = dofile(HERE .. "coldstore.lua")
local Memory = dofile(HERE .. "memory.lua")
local DirectHosts = dofile(HERE .. "directhosts.lua")
local Stream = dofile(HERE .. "stream.lua")
local Queue = dofile(HERE .. "queue.lua")
local Extensions = dofile(HERE .. "extensions.lua")
local KeepAwake = dofile(HERE .. "keepawake.lua")

local App = {}
App.__index = App
App.HERE = HERE
App.VERSION = "0.3.0"

local DEFAULT_PREFS = {
    library_columns = 0,            -- 0 = automatic
    library_display = "grid",       -- grid | list
    library_sort = "last_read", library_sort_desc = true, -- most recently read first
    library_filter = {},            -- downloaded/unread/started/bookmarked/completed = true|false
    show_chapter_badge = false, show_unread_badge = false, show_download_badge = false, show_lang_badge = false,
    color_covers = false,           -- keep covers in colour (colour screens only)
    show_category_tabs = true, show_category_counts = true,
    chapter_sort = "number", chapter_sort_desc = true,
    chapter_filter = {},            -- unread/downloaded/bookmarked
    downloaded_only = false, incognito = false,
    start_in_manga = true,          -- open KomaHon when KOReader starts
    show_continue_button = true,    -- play button on library covers
    sync_auto = true,               -- SyncYomi: sync on open, after reading, on Wi-Fi
    auto_download_new = false, auto_download_limit = 5,
    keep_read_chapters = 3,         -- after reading: false keep all, 0 delete when left, N keep the last N read
    download_ahead = "auto",        -- chapters fetched ahead while reading: "auto" (1-3 by length), 0 off, 1-5
    update_only_ongoing = false, update_skip_unread = false,
    update_on_open = true, last_library_update = 0,
    reader_mode = "ltr",            -- ltr | rtl | vertical | webtoon
    reader_fit = "page",            -- page | width (default; a manga's own entry.reader_fit wins)
    reader_rotate = false,          -- open manga in landscape (default; entry.reader_rotate wins)
    tracker_auto_update = true,
    double_tap_zoom = true,
    browse_langs = { all = true, en = true },
    show_nsfw = false,
    open_next_at_end = "transition", -- transition (tap to continue) | always
    crop_borders = false,           -- fit the content, not the page (autocrop.lua)
    crop_noise = 0.02,              -- share of a row or column that may be non-white and still count as border
    sleep_screen = "page",          -- page | logo | name | text (sleepscreen.lua)
    finish_downloads_before_sleep = true, -- a cover close waits for the queue (keepawake.lua)
    parallel_downloads = 1,         -- chapters downloaded at once (1-3, Queue.MAX_PARALLEL)
    show_in_kobo_library = false,   -- Kobo: downloads in "Manga" (Nickel lists them) or ".Manga" (hidden)
    wifi_after_sleep = true,        -- Wi-Fi back on after sleep when it was on (App:onDeviceResume)
}

local function now() return os.time() end

-- Chapter lists stay in their files and are read when a screen needs them
-- (coldstore.lua). false: every list is held in memory, as older builds did.
App.LAZY_CHAPTERS = true

function App.get()
    local existing = package.loaded["mangalibrary.app_instance"]
    if existing then return existing end
    local app = setmetatable({}, App)
    package.loaded["mangalibrary.app_instance"] = app
    app:init()
    return app
end

function App:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/mangalibrary.lua")
    -- Every stored value a screen may show counts as a change (see uiGen).
    self.ui_gen = 0
    do
        local settings = self.settings
        local save_setting, del_setting = settings.saveSetting, settings.delSetting
        settings.saveSetting = function(s, ...) self.ui_gen = (self.ui_gen or 0) + 1; return save_setting(s, ...) end
        settings.delSetting = function(s, ...) self.ui_gen = (self.ui_gen or 0) + 1; return del_setting(s, ...) end
    end
    Memory.log("start")
    self:loadLibrary()
    self.categories = self.settings:readSetting("categories") or {}
    self.prefs = self.settings:readSetting("prefs") or {}
    self.stack = {}
    self.async = Async -- for "Send logs" (job counts)
    self.update_status = nil
    self.sources, self.source_errors = {}, {}
    self.http = HTTP.new(function(fn)
        -- Blocking per-request fork used by code that runs on the UI thread.
        local Trapper = require("ui/trapper")
        local completed, ok, value = Trapper:dismissableRunInSubprocess(function()
            local success, result = pcall(fn)
            return success, result
        end, "Connecting… Tap to cancel.")
        if not completed then error("Cancelled", 0) end
        if not ok then error(tostring(value), 0) end
        return value
    end)
    self.http_direct = HTTP.new() -- for code already inside a background job
    self.extensions = Extensions.new(self)
    self:loadChapterFiles()
    self:setupMemory()
    self:loadSources()
    self:migrate()
    pcall(self.pruneTemporary, self)
    self.covers = CoverCache.new(DataStorage:getDataDir() .. "/cache/mangalibrary-covers", function()
        local top = self:top()
        if top and not top.closed and top.onCoversUpdated then top:onCoversUpdated() end
    end)
    -- Sites that refuse downloads from this reader, remembered for a few
    -- hours by the cover and the chapter downloads alike (separate processes).
    self.direct_hosts = DirectHosts.new(DataStorage:getDataDir() .. "/cache/mangalibrary-direct-hosts")
    self.covers.direct_hosts = self.direct_hosts
    self.covers.backfill = function(limit) return self:missingCovers(limit) end
    self.covers.online = function() return self:isOnline() end
    UIManager:scheduleIn(60, function() pcall(self.pruneCovers, self) end)
    UIManager:scheduleIn(180, function() pcall(self.pruneWorkingDirs, self) end)
    self:applyColorCovers()
    self.covers.busy = function() return Async.running > 0 or (self.queue and self.queue.worker ~= nil) end
    self.queue = Queue.new{
        settings = self.settings, library = self.library, sources = self.sources,
        root = function() return self:downloadDir() end,
        on_change = function(items) self:onQueueChange(items) end,
        parallel = function() return self:pref("parallel_downloads") end,
    }
    self.queue.download.direct_hosts = self.direct_hosts
    -- The queue checkpoints on every downloaded page; route that through the
    -- coalesced save instead of rewriting the settings file each time.
    self.queue._save = function(q)
        self.settings:saveSetting("download_queue", q.items)
        self.settings:saveSetting("download_queue_sequence", q.sequence)
        self:saveSettings()
        if q.on_change then q.on_change(q.items) end
    end
    self.queue.on_entry = function(entry) self:save(entry) end
    self.queue.is_online = function() return self:isOnline() end
    self.queue.on_storage_full = function(free) self:onStorageFull(free) end
    KeepAwake.install(self)
    -- Chapters opened to read online in an earlier session that never
    -- finished: nobody waits for them now.
    self.queue:dropStaleTemporary()
    -- Downloads that moved between "Manga" and ".Manga" (setting "Show
    -- downloads in the Kobo library") before the queue writes anything.
    pcall(self.applyDownloadFolder, self)
    pcall(self.pruneStorage, self) -- after the queue: its manga are kept
    pcall(self.mergeDuplicates, self)
    self.queue:start()
end

-- Online: Wi-Fi is on and has an address. NetworkMgr:isOnline() is not asked:
-- it looks a host name up, and when that is slow or fails on a working
-- connection (right after wake-up, a network that blocks the name), the
-- reader would be asked to turn on Wi-Fi that is on.
function App:isOnline()
    if os.getenv("MANGA_LIBRARY_OFFLINE_OK") == "1" then return true end
    local ok, connected = pcall(function() return NetworkMgr:isWifiOn() and NetworkMgr:isConnected() end)
    return ok and connected and true or false
end

-- Downloads need Wi-Fi: ask for it only when the user queued something.
-- Declined: the chapters stay queued and read "Waiting for Wi-Fi".
function App:wantNetworkForQueue()
    if self:queueLeft() == 0 then return end
    if self:isOnline() then return self.queue:start() end
    self:needNetwork(function() self.queue:start() end, { queue = true })
end

-- Resume the download queue (the Download queue's play button). Failed
-- downloads the reader asked for are queued again, cancelled ones are not.
-- Returns the number queued again.
function App:resumeDownloads()
    local q = self.queue
    q:resume()
    local again = 0
    for _, item in ipairs(q.items) do
        if item.status == "failed" and not item.preload and not item.temporary then
            if q:retry(item.id) then again = again + 1 end
        end
    end
    self:wantNetworkForQueue()
    return again
end

-- Retry failed downloads (ids), asking for Wi-Fi when it is off.
function App:retryDownloads(ids)
    local q = self.queue
    local n = 0
    for _, id in ipairs(ids) do if q:retry(id) then n = n + 1 end end
    if n > 0 then self:wantNetworkForQueue() end
    return n
end

-- Queue work the reader asked for (preloads and chapters read online are a
-- convenience and a cache, and do not count): chapters waiting or
-- downloading. Returns their number.
local ACTIVE = { queued = true, downloading = true, building = true }
function App:queueLeft()
    local n = 0
    for _, item in ipairs(self.queue and self.queue.items or {}) do
        if ACTIVE[item.status] and not item.preload and not item.temporary then n = n + 1 end
    end
    return n
end

-- Something is downloading right now (what the Download queue's button shows
-- as "pause"); waiting, paused and offline queues are not running.
function App:queueRunning()
    local q = self.queue
    return q ~= nil and not q:isPaused() and q:running() > 0
end

-- Downloads are running or about to (not paused). keepawake.lua waits for these.
function App:queueBusy()
    local q = self.queue
    if not q or q:isPaused() then return false end
    return self:queueLeft() > 0
end

-- One line for the library: nil when the queue has nothing for the reader.
function App:queueStatus()
    local q = self.queue
    local left = self:queueLeft()
    if not q or left == 0 then return nil end
    if q:isPaused() then
        return q.storage_full and ("Paused: storage full · " .. left .. " left") or ("Downloads paused · " .. left .. " left")
    end
    if q.worker then
        local KeepAwake = package.loaded["mangalibrary.keepawake"]
        local waiting = KeepAwake and KeepAwake.wait ~= nil
        return "Downloading · " .. left .. " left" .. (waiting and " · sleeps when done" or "")
    end
    if q.waiting_network or not self:isOnline() then return "Waiting for Wi-Fi · " .. left .. " left" end
    return left .. " waiting to download"
end

-- Failed for reasons that pass (no memory for the worker, the network
-- dropped, KOReader restarted): tried again when the app opens.
App.TRANSIENT_FAILURES = { "Could not start download worker", "HTTPS connection or timeout failed",
    "Worker stopped without a result", "Background task ended without a result", "Timed out after" }
App.AUTO_RETRIES = 2

-- Start unfinished downloads by themselves (app opened, Wi-Fi connected,
-- woke up): only when online, never asking for Wi-Fi. A queue paused by the
-- reader stays paused; one paused because the storage was full goes on once
-- there is room again.
function App:autoStartQueue(why)
    local q = self.queue
    if not q or not self:isOnline() then return false end
    if q:isPaused() then
        local free = q.storage_full and q:freeSpace()
        local Download = dofile(HERE .. "download.lua")
        if not (free and free >= Download.RESERVE_BYTES * 2) then return false end
        logger.info("mangalibrary: storage has room again; resuming downloads (" .. tostring(why) .. ")")
        q:resume()
    end
    local retried = 0
    for _, item in ipairs(q.items) do
        -- Only downloads the reader asked for, of chapters still unread: a
        -- chapter opened to read online or preloaded once is not fetched
        -- again later by itself.
        local entry = item.manga and item.source_id and self.library[App.key(item.source_id, item.manga.id)]
        local read = entry and entry.read and item.chapter and entry.read[tostring(item.chapter.id)]
        if item.status == "failed" and not item.preload and not item.temporary and not read
            and (item.auto_retries or 0) < App.AUTO_RETRIES then
            local err = tostring(item.error or "")
            for _, pattern in ipairs(App.TRANSIENT_FAILURES) do
                if err:find(pattern, 1, true) then
                    item.auto_retries = (item.auto_retries or 0) + 1
                    q:retry(item.id)
                    retried = retried + 1
                    break
                end
            end
        end
    end
    if self:queueLeft() == 0 and retried == 0 then return false end
    logger.info("mangalibrary: starting downloads (" .. tostring(why) .. "): " .. self:queueLeft() .. " left"
        .. (retried > 0 and (", " .. retried .. " failed tried again") or ""))
    q:start()
    return true
end

-- Wi-Fi went off for sleep (KOReader turns it off before suspending; the
-- reader did not). Remembered so it comes back on after waking up.
function App:onNetworkDisconnecting()
    self.wifi_slept = Device.screen_saver_mode and true or false
end

-- Woke up: Wi-Fi back on when it was on before sleep and KomaHon is in use,
-- the way KOReader's own "Restore Wi-Fi connection on resume" does it (which
-- does it already when it is set). Then unfinished downloads go on.
function App:onDeviceResume()
    local restore = self.wifi_slept and self:pref("wifi_after_sleep") ~= false
    self.wifi_slept = false
    if restore and not self:isOnline() and self:inUse() then
        local own = G_reader_settings and G_reader_settings:isTrue("auto_restore_wifi") and NetworkMgr.wifi_was_on
        local ok, can = pcall(function() return Device:hasWifiRestore() end)
        if ok and can and not own and not NetworkMgr.pending_connectivity_check and NetworkMgr.restoreWifiAsync then
            logger.info("mangalibrary: Wi-Fi was on before sleep; turning it back on")
            pcall(NetworkMgr.restoreWifiAsync, NetworkMgr)
            pcall(NetworkMgr.scheduleConnectivityCheck, NetworkMgr)
        end
    end
    self:autoStartQueue("resume")
end

function App:onNetworkConnected()
    self:autoStartQueue("Wi-Fi connected")
    if self.net then self:netDone(self.net) end
end

-- A KomaHon screen is up or a chapter opened from it is being read.
function App:inUse()
    if self.reading then return true end
    local top = self:top()
    return top ~= nil and not top.closed
end

-- Enqueue without ever raising into a tap handler (queue full, bad data).
function App:enqueue(source, manga, chapter, opts)
    local ok, job, added = pcall(self.queue.enqueue, self.queue, source, manga, chapter, opts)
    if ok then return job, added end
    if not self.queue_full_warned then
        self.queue_full_warned = true
        UIManager:scheduleIn(5, function() self.queue_full_warned = false end)
        self:message("Could not queue more chapters:\n" .. tostring(job))
    end
    return nil, false
end

-- Older (September) builds stored entries without `favorite`. Everything they
-- saved was explicitly added, so keep it in the library.
function App:migrate()
    -- September builds kept one AniList token and entry.anilist links.
    local legacy = self.settings:readSetting("anilist_token")
    if legacy then
        local ok, Trackers = pcall(dofile, HERE .. "trackers/init.lua")
        if ok and type(Trackers) == "table" and Trackers.migrateLegacy then
            local creds = self.settings:readSetting("trackers") or {}
            if Trackers.migrateLegacy(creds, legacy, self.library) then
                self.settings:saveSetting("trackers", creds)
                self.settings:delSetting("anilist_token")
                self:save()
            end
        end
    end
    if self.settings:readSetting("model_version") == 2 then return end
    for _, entry in pairs(self.library) do
        if entry.favorite == nil then entry.favorite = true end
        entry.date_added = entry.date_added or now()
        entry.fetched = entry.fetched or {}
    end
    self.settings:saveSetting("model_version", 2)
    self:save()
end

function App:pref(key)
    local value = self.prefs[key]
    if value == nil then return DEFAULT_PREFS[key] end
    return value
end
function App:setPref(key, value)
    self.prefs[key] = value
    self:saveSettings()
end

-- Storage: one small file per manga (settings/mangalibrary-library/), one
-- file per chapter list (mangalibrary-chapters/), and the settings file for
-- everything else. Rewriting the whole library took seconds on a Kobo, so:
--   App:save(entry)   that manga changed (reading progress, read marks...)
--   App:saveSettings() prefs, queue, sync state...
--   App:save()        unknown change: every manga is re-serialised, but only
--                     the files whose content changed are written
-- Writes are coalesced (2 s); KOReader's FlushSettings (suspend, exit) and
-- leaving the reader force an immediate flush.
function App:save(entry)
    -- Any change invalidates the per-build caches (badges, next chapter).
    self.lib_gen = (self.lib_gen or 0) + 1
    self.ui_gen = (self.ui_gen or 0) + 1
    if type(entry) == "table" and entry.manga and entry.source then
        self.dirty_keys = self.dirty_keys or {}
        self.dirty_keys[self:entryKey(entry)] = true
        if self._count_cache then self._count_cache[entry] = nil end
    else
        self._count_cache = nil
        self.dirty_all = true
        self.settings_dirty = true
    end
    self:_scheduleFlush()
end

function App:saveSettings()
    self.ui_gen = (self.ui_gen or 0) + 1
    self.settings_dirty = true
    self:_scheduleFlush()
end

-- Changes whenever something a screen shows may have changed: the library,
-- any setting, the download queue, covers, sync or update progress. A screen
-- that was drawn under this value and is shown again under the same one
-- would draw the same page (see _show).
function App:uiGen()
    return self.ui_gen .. "/" .. (self.covers and self.covers.gen or 0) .. "/" .. tostring(self.update_status)
end

function App:_scheduleFlush()
    self.dirty = true
    if self.save_scheduled then return end
    self.save_scheduled = true
    UIManager:scheduleIn(2, function() self:_flushSlice() end)
end

function App:libraryDir()
    local dir = DataStorage:getSettingsDir() .. "/mangalibrary-library"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end
-- Both storage folders, checked once per flush (not once per manga).
function App:_storageDirs()
    return self:chapterDir(), self:libraryDir()
end
local function entry_file(dir, key)
    return dir .. "/" .. sha2.md5(key) .. ".lua"
end

function App:loadLibrary()
    self.entry_saved = {} -- key -> hash of the text last written (skip unchanged files)
    self.store = self:_newStore()
    local legacy = self.settings:readSetting("library")
    local dir = self:libraryDir()
    local has_files = false
    for file in lfs.dir(dir) do
        if file:match("^%x+%.lua$") then has_files = true; break end
    end
    if type(legacy) == "table" and not has_files then
        -- Older versions kept the library in the settings file: move it out
        -- on the next flush.
        self.library = legacy
        self.dirty_all, self.settings_dirty, self.dirty = true, true, true
        return
    end
    self.library = {}
    for file in lfs.dir(dir) do
        if file:match("^%x+%.lua$") then
            local f = io.open(dir .. "/" .. file, "rb")
            local text = f and f:read("*a")
            if f then f:close() end
            local fn = text and loadstring(text, file)
            if fn then
                setfenv(fn, {})
                local ok, rec = pcall(fn)
                if ok and type(rec) == "table" and type(rec.key) == "string" and type(rec.entry) == "table" then
                    self.library[rec.key] = rec.entry
                    self.entry_saved[rec.key] = ColdStore.hash(text)
                    self.store:coolMihon(rec.key, rec.entry)
                else
                    logger.warn("mangalibrary: unreadable library file", file)
                end
            end
        end
    end
    if type(legacy) == "table" then
        -- Once manga have their own files those are the library. A copy in
        -- the settings file is then an older one (earlier builds left one
        -- behind when a download was interrupted): taking it whole would
        -- undo everything read since. Only manga that have no file yet
        -- come from it, then it is dropped.
        for key, entry in pairs(legacy) do
            if self.library[key] == nil and type(entry) == "table" then
                self.library[key] = entry
                self.dirty_keys = self.dirty_keys or {}
                self.dirty_keys[key] = true
            end
        end
        logger.warn("mangalibrary: dropping the old library copy in the settings file")
        self.settings.data.library = nil
        self.settings_dirty, self.dirty = true, true
    end
end

function App:chapterDir()
    local dir = DataStorage:getSettingsDir() .. "/mangalibrary-chapters"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end
local function chapter_file(dir, key)
    local name = key:gsub("[^%w_.-]", "_")
    if #name > 180 then name = name:sub(1, 120) .. "_" .. #key .. "_" .. name:sub(-50) end
    return dir .. "/" .. name .. ".lua"
end
function App:_newStore()
    return ColdStore.new{
        entry_path = function(key) return entry_file(self:libraryDir(), key) end,
        chapter_path = function(key) return chapter_file(self:chapterDir(), key) end,
    }
end
function App:loadChapterFiles()
    self.chapters_saved = setmetatable({}, { __mode = "v" })
    local dir = self:chapterDir()
    for key, entry in pairs(self.library) do
        if rawget(entry, "chapters") then
            -- Older format kept chapters inline: written out on next flush.
        elseif App.LAZY_CHAPTERS then
            self.store:adopt(key, entry)
        else
            local chapters = ColdStore.loadTable(chapter_file(dir, key))
            if chapters then
                entry.chapters = chapters
                self.chapters_saved[key] = chapters
            end
        end
    end
end

-- Every manga as a plain table that holds its chapter list and all of its
-- Mihon data: what a sync or a backup works on. Called in the background
-- task that needs it (the tables of the UI process stay small).
function App:warmLibrary()
    local store = self.store
    for key, entry in pairs(self.library) do
        store:warmMihon(entry)
        if store:keyOf(entry) then
            local unwritten = store:pending(key)
            store:release(entry)
            if not unwritten then self.chapters_saved[key] = rawget(entry, "chapters") end
            store:forget(key)
        end
    end
end

-- The opposite, for every manga whose files hold what memory holds.
function App:coolLibrary()
    local store = self.store
    if self.dirty_all then return end
    local busy = {}
    for key in pairs(self.dirty_keys or {}) do busy[key] = true end
    for key in pairs(self.unsaved_keys or {}) do busy[key] = true end
    local work = self.flush_work
    if work then for i = work.i, #work.keys do busy[work.keys[i]] = true end end
    for key, entry in pairs(self.library) do
        if not busy[key] and self.entry_saved[key] then
            store:coolMihon(key, entry)
            if App.LAZY_CHAPTERS and not store:keyOf(entry) then
                local list = rawget(entry, "chapters")
                if list == nil or self.chapters_saved[key] == list then store:adopt(key, entry, list) end
            end
        end
    end
end

-- Memory log, what to free when memory is short, the one message when
-- background work cannot start (memory.lua).
function App:setupMemory()
    collectgarbage("collect")
    local n = 0
    for _ in pairs(self.library) do n = n + 1 end
    Memory.log("library loaded, " .. n .. " manga")
    Memory.context = function()
        local parts = {}
        if Async.running > 0 then parts[#parts + 1] = Async.running .. " task(s)" end
        if self.queue and self.queue.worker then parts[#parts + 1] = "downloading" end
        if self.reading then parts[#parts + 1] = "reading" end
        return table.concat(parts, ", ")
    end
    Memory.tell = function(text) self:message(text) end
    Memory.onFree("chapter lists", function() self.store:dropLists() end)
    Memory.onFree("covers", function()
        -- Drawn screens hold these images; hidden ones build theirs again.
        if #self.stack > 0 then return end
        self._kit = self._kit or dofile(HERE .. "ui/kit.lua")
        if self._kit.dropImages then self._kit.dropImages() end
    end)
    Memory.startPeriodic(function()
        return #self.stack > 0 or self.reading ~= nil or (self.queue and self.queue.worker ~= nil)
    end)
end

-- Returns true only when the whole text is in place. A full disk often shows
-- only at close() (a small file sits in the buffer until then): renaming
-- after a failed close would put a cut-off file over the good one, and a
-- manga whose file cannot be read is gone from the library at the next start.
local function write_atomic(path, text)
    local part = path .. ".part"
    local f = io.open(part, "wb")
    if not f then return false end
    local ok = f:write(text)
    local closed = f:close()
    if not (ok and closed) then
        os.remove(part)
        return false
    end
    return os.rename(part, path) and true or false
end

-- Write (or remove) the files of one manga. Unchanged files are not written.
function App:_flushKey(key, cdir, ldir)
    local dump = require("dump")
    local store = self.store
    local entry = self.library[key]
    if not entry then
        -- Left the library.
        if self.entry_saved[key] then
            os.remove(entry_file(ldir, key))
            os.remove(chapter_file(cdir, key))
            self.entry_saved[key] = nil
        end
        store:forget(key)
        return
    end
    -- An adopted entry (coldstore.lua) has a list to write only after one
    -- was assigned; a plain one holds its list.
    local adopted = store:keyOf(entry) ~= nil
    local chapters
    if adopted then chapters = store:pending(key) else chapters = rawget(entry, "chapters") end
    local failed = false
    if chapters and (adopted or self.chapters_saved[key] ~= chapters) then
        if write_atomic(chapter_file(cdir, key), "return " .. dump(chapters) .. "\n") then
            if adopted then store:written(key, chapters) else self.chapters_saved[key] = chapters end
        else
            failed = true
        end
    end
    -- The file carries all of the Mihon data: read the parts memory dropped.
    -- When it cannot be read right now, it is left as it is for a later try.
    local whole = store:warmMihon(entry)
    if not adopted then rawset(entry, "chapters", nil) end
    local ok, text = pcall(ColdStore.dump, { key = key, entry = entry })
    if not adopted then rawset(entry, "chapters", chapters) end
    if not whole then
        failed = true
    elseif ok then
        text = "return " .. text .. "\n"
        local hash = ColdStore.hash(text)
        local in_file = hash == self.entry_saved[key]
        if not in_file then
            if write_atomic(entry_file(ldir, key), text) then
                self.entry_saved[key] = hash
                in_file = true
            else
                failed = true
            end
        end
        if in_file then
            store:coolMihon(key, entry)
            if App.LAZY_CHAPTERS and not adopted and not failed then store:adopt(key, entry, chapters) end
        end
    else
        logger.warn("mangalibrary: cannot save", key, text)
    end
    -- A write that failed (storage full, card error) is tried again with
    -- the next save or flush instead of being forgotten.
    if failed then
        self.unsaved_keys = self.unsaved_keys or {}
        if not self.unsaved_keys[key] then logger.warn("mangalibrary: could not write the files of", key) end
        self.unsaved_keys[key] = true
    elseif self.unsaved_keys then
        self.unsaved_keys[key] = nil
        if next(self.unsaved_keys) == nil then self.unsaved_keys = nil end
    end
end

-- Move what is marked dirty into the list of keys still to write.
function App:_takeFlushWork()
    local work = self.flush_work or { keys = {}, i = 1 }
    self.flush_work = work
    local keys = work.keys
    if self.dirty_all then
        for key in pairs(self.library) do keys[#keys + 1] = key end
        for key in pairs(self.entry_saved) do
            if not self.library[key] then keys[#keys + 1] = key end
        end
    else
        for key in pairs(self.dirty_keys or {}) do keys[#keys + 1] = key end
        -- Writes that failed last time.
        for key in pairs(self.unsaved_keys or {}) do
            if not (self.dirty_keys and self.dirty_keys[key]) then keys[#keys + 1] = key end
        end
    end
    self.dirty_keys, self.dirty_all = nil, false
    return work
end

function App:_flushSettings()
    if self.settings_dirty then
        self.settings_dirty = false
        local data = self.settings.data
        -- A library still kept in the settings file (older versions) leaves
        -- it only once every manga has its own file.
        if not self.unsaved_keys then data.library = nil end
        data.categories, data.prefs = self.categories, self.prefs
        local ok, err = pcall(self.settings.flush, self.settings)
        if not ok then logger.warn("mangalibrary: saving settings failed", err) end
    end
end

-- Write everything now (KOReader's FlushSettings, leaving the reader, exit,
-- before a sync).
function App:flush()
    local work = self:_takeFlushWork()
    local cdir, ldir = self:_storageDirs()
    for i = work.i, #work.keys do self:_flushKey(work.keys[i], cdir, ldir) end
    self.flush_work = nil
    self:_flushSettings()
    self.save_scheduled = false
    self.dirty = false
end

-- The coalesced save (2 s after a change). One manga is quick; an unknown
-- change (App:save() without an entry: every manga is serialised again)
-- took many seconds in one go on a Kobo, during which no tap was handled.
-- So it is written in short slices with the UI running in between.
App.FLUSH_SLICE_SECONDS = 0.05
function App:_flushSlice()
    if not self.save_scheduled then return end -- a full flush ran meanwhile
    local work = self:_takeFlushWork()
    local keys = work.keys
    local gettime = require("socket").gettime
    local stop = gettime() + App.FLUSH_SLICE_SECONDS
    local cdir, ldir = self:_storageDirs()
    while work.i <= #keys do
        self:_flushKey(keys[work.i], cdir, ldir)
        work.i = work.i + 1
        if gettime() >= stop then break end
    end
    if work.i <= #keys then
        UIManager:scheduleIn(0.1, function() self:_flushSlice() end)
        return
    end
    self.flush_work = nil
    self:_flushSettings()
    self.save_scheduled = false
    if self.unsaved_keys and not self.save_failed_warned then
        self.save_failed_warned = true
        pcall(self.toast, self, "Could not save your library. Is the storage full?")
    elseif not self.unsaved_keys then
        self.save_failed_warned = nil
    end
    -- Something was saved while the slices ran.
    if self.dirty_all or self.dirty_keys or self.settings_dirty then
        self:_scheduleFlush()
    else
        self.dirty = false
    end
end

-- Kobo: Nickel lists every folder of the storage in its library, so the
-- manga folders ("Manga" on the device, "Manga" on the SD card) are shown
-- there as books. A folder whose name starts with a dot is skipped by Nickel.
-- The setting "Show downloads in the Kobo library" picks the name.
local KOBO_FOLDER = "^(/mnt/onboard)/%.?Manga$"
local KOBO_SD_FOLDER = "^(/mnt/sd)/%.?Manga$"

--- The download folder as the setting "Show downloads in the Kobo library"
-- wants it: "<root>/Manga" or "<root>/.Manga" (other folders stay as they are).
function App.koboFolder(path, show)
    if type(path) ~= "string" then return path end
    local root = path:match(KOBO_FOLDER) or path:match(KOBO_SD_FOLDER)
    if not root then return path end
    return root .. (show and "/Manga" or "/.Manga")
end

function App:downloadDir()
    local configured = self.settings:readSetting("download_dir")
    local path
    if configured then path = configured
    elseif Device:isKobo() then path = dofile(HERE .. "storage.lua").defaultFolder() or "/mnt/onboard/Manga"
    elseif Device:isKindle() then return "/mnt/us/manga"
    elseif Device:isPocketBook() then return "/mnt/ext1/Manga"
    elseif Device:isAndroid() then
        local ok, android = pcall(require, "android")
        if ok and android.getExternalStoragePath then return android.getExternalStoragePath() .. "/Manga" end
    end
    if path and Device:isKobo() then return App.koboFolder(path, self:pref("show_in_kobo_library") == true) end
    return path or (DataStorage:getFullDataDir() .. "/manga")
end

local function swap_prefix(path, from, to)
    if type(path) == "string" and path:sub(1, #from + 1) == from .. "/" then return to .. path:sub(#from + 1) end
end

--- The same download file under the other spelling of its Kobo folder
-- ("Manga" or ".Manga"), or nil.
function App.otherKoboPath(path)
    if type(path) ~= "string" then return nil end
    for _, root in ipairs({ "/mnt/onboard", "/mnt/sd" }) do
        local shown, hidden = root .. "/Manga", root .. "/.Manga"
        local p = swap_prefix(path, shown, hidden) or swap_prefix(path, hidden, shown)
        if p then return p end
    end
end

--- Move the downloads between "Manga" and ".Manga" when the setting changed
-- (a rename in the same folder, so no copy and no extra space is needed),
-- then point every stored path (library, queue) at the new place. Nothing
-- happens while chapters download. Returns ok, error_text.
function App:applyDownloadFolder()
    if not Device:isKobo() then return true end
    local configured = self.settings:readSetting("download_dir") or "/mnt/onboard/Manga"
    local root = configured:match(KOBO_FOLDER) or configured:match(KOBO_SD_FOLDER)
    if not root then return true end -- another folder: nothing to move
    local show = self:pref("show_in_kobo_library") == true
    local target = root .. (show and "/Manga" or "/.Manga")
    local from = root .. (show and "/.Manga" or "/Manga")
    local mode = lfs.attributes(from, "mode")
    if mode == "directory" then
        if self.queue and self.queue:running() > 0 then return false, "Downloads are running" end
        local parent = target:match("^(.*)/[^/]+$")
        if lfs.attributes(target, "mode") == "directory" then
            -- Both exist (an earlier move stopped half way): move what is not there yet.
            local failed = 0
            for name in lfs.dir(from) do
                if name ~= "." and name ~= ".." then
                    if lfs.attributes(target .. "/" .. name, "mode") then failed = failed + 1
                    elseif not os.rename(from .. "/" .. name, target .. "/" .. name) then failed = failed + 1 end
                end
            end
            if failed > 0 then return false, failed .. " items could not be moved" end
            os.remove(from)
        else
            if not lfs.attributes(parent, "mode") then return false, "Folder missing" end
            local ok, err = os.rename(from, target)
            if not ok then return false, tostring(err) end
        end
        logger.info("mangalibrary: downloads moved from", from, "to", target)
    end
    -- Stored paths: whatever still names the old spelling.
    local changed = 0
    for _, entry in pairs(self.library) do
        local touched = false
        for _, record in pairs(entry.downloads or {}) do
            local p = type(record) == "table" and swap_prefix(record.path, from, target)
            if p then record.path = p; touched = true end
        end
        if touched then self:save(entry); changed = changed + 1 end
    end
    local queue_changed = false
    for _, item in ipairs(self.queue and self.queue.items or {}) do
        local p = swap_prefix(item.path, from, target)
        if p then item.path = p; queue_changed = true end
    end
    if queue_changed then self.queue:_save() end
    return true
end

--- Move every download to another folder: the plan first (what and how big,
-- whether it fits), then one file per App:moveStep call. Stored paths (library,
-- queue) follow each file as it moves, so an interrupted move leaves
-- everything openable. Returns plan or nil, error_text; plan.missing > 0
-- means the target is too small.
function App:planMove(new_dir)
    local Storage = dofile(HERE .. "storage.lua")
    local old = self:downloadDir():gsub("/+$", "")
    new_dir = new_dir:gsub("/+$", "")
    if self.queue and self.queue:running() > 0 then return nil, "Downloads are running" end
    if new_dir == old then return nil, "Same folder" end
    if new_dir:sub(1, #old + 1) == old .. "/" or old:sub(1, #new_dir + 1) == new_dir .. "/" then
        return nil, "One folder is inside the other"
    end
    local tree = Storage.tree(old)
    local plan = { old = old, new = new_dir, files = tree.files, dirs = tree.dirs, bytes = tree.bytes, index = 0, moved = 0 }
    local to = Storage.space(new_dir)
    local same = false
    do
        -- Same volume: files are renamed, nothing is copied.
        local vols = Storage.volumes()
        local a, b = Storage.volumeOf(vols, old), Storage.volumeOf(vols, new_dir)
        same = a ~= nil and a == b
    end
    plan.same_volume = same
    if not same and tree.bytes > 0 then
        local need = tree.bytes + dofile(HERE .. "download.lua").RESERVE_BYTES
        local free = to and to.free
        if free and free < need then plan.missing = need - free end
    end
    -- Stored paths by file.
    plan.records = {}
    for _, entry in pairs(self.library) do
        for _, record in pairs(entry.downloads or {}) do
            if type(record) == "table" and record.path then plan.records[record.path] = plan.records[record.path] or {}
                table.insert(plan.records[record.path], { record = record, entry = entry }) end
        end
    end
    plan.chapters = 0
    for path in pairs(plan.records) do if path:sub(1, #old + 1) == old .. "/" then plan.chapters = plan.chapters + 1 end end
    return plan
end

--- One file. Returns done, error_text (done = nothing left to move).
function App:moveStep(plan)
    local Storage = dofile(HERE .. "storage.lua")
    plan.touched = plan.touched or {}
    local item = plan.files[plan.index + 1]
    if not item then
        -- Finish: the target has every file; remove the emptied folders.
        for i = #plan.dirs, 1, -1 do lfs.rmdir(plan.dirs[i]) end
        lfs.rmdir(plan.old)
        for entry in pairs(plan.touched) do self:save(entry) end
        if plan.queue_changed then self.queue:_save() end
        plan.finished = true
        return true
    end
    local rel = item.path:sub(#plan.old + 1)
    local target = plan.new .. rel
    local ok, err = Storage.mkdirs(target:match("^(.*)/[^/]+$"))
    if ok then
        if lfs.attributes(target, "mode") then
            ok, err = false, "already exists: " .. target
        elseif plan.same_volume then
            ok, err = os.rename(item.path, target)
        else
            ok, err = Storage.copyFile(item.path, target)
            if ok then os.remove(item.path) end
        end
    end
    if not ok then return false, tostring(err) end
    for _, r in ipairs(plan.records[item.path] or {}) do
        r.record.path = target
        plan.touched[r.entry] = true
    end
    for _, q in ipairs(self.queue and self.queue.items or {}) do
        if q.path == item.path then q.path = target; plan.queue_changed = true end
    end
    plan.index, plan.moved = plan.index + 1, plan.moved + item.size
    if plan.index % 20 == 0 then
        for entry in pairs(plan.touched) do self:save(entry) end
        plan.touched = {}
        if plan.queue_changed then self.queue:_save(); plan.queue_changed = false end
    end
    return false
end

-- Sources ------------------------------------------------------------------
local function valid_source(source)
    return type(source) == "table" and source.id and source.name
        and type(source.chapters) == "function" and type(source.pages) == "function"
        and (type(source.search) == "function" or type(source.popular) == "function")
end

function App:registerSource(source, origin)
    if not valid_source(source) then return false end
    source.origin = source.origin or origin
    source.lang = source.lang or source.language or "en"
    -- Older adapters only implemented search(""), which meant popular.
    if not source.popular then
        function source.popular(src, http, page) return src:search(http, "", page) end
    end
    if not source.search then
        function source.search(src, http, query, page) return src:popular(http, page) end
    end
    self.sources[source.id] = source
    return true
end

-- Every source is a Mihon extension on the Suwayomi server; the adapters
-- are made from the cached source list (extensions.lua).
function App:loadSources()
    self.ui_gen = (self.ui_gen or 0) + 1
    for id in pairs(self.sources) do self.sources[id] = nil end
    self.source_errors = {}
    self.gone_count = nil
    self:removedSources()
    self.extensions:registerSources()
    self:applyAliases()
end

-- Source aliases: a manga kept under "mihon:<id>" (a restore or a sync whose
-- extension was missing) works again once the extension is on the server:
-- the old id is made another name of the installed source ("suwayomi:<id>")
-- instead of moving the manga. Saved as setting source_aliases.
function App:applyAliases()
    local aliases = self.settings:readSetting("source_aliases")
    if type(aliases) ~= "table" then return end
    for old, new in pairs(aliases) do
        local target = self.sources[new]
        if target and not self.sources[old] then
            self.sources[old] = setmetatable({ id = old, alias_of = new }, { __index = target })
        end
    end
    self.gone_count = nil
end

-- Sources KomaHon used to ship as Lua code (removedsources.lua). Their
-- manga stay in the library; backups and sync still need their Mihon ids.
function App:removedSources()
    if not self.removed_sources then
        self.removed_sources = dofile(HERE .. "removedsources.lua")
        local ok, Backup = pcall(dofile, HERE .. "backup.lua")
        if ok then self.removed_sources.register(Backup) end
    end
    return self.removed_sources
end

--- True when nothing can load this source's manga any more: a removed
-- built-in source, or one a backup named that no server runs. (A Suwayomi
-- source the server lacks is not gone: it is installed there on demand.)
-- Such manga keep their read state and downloads, and are moved to a
-- Suwayomi source with Migrate.
function App:sourceGone(id)
    if type(id) == "table" then id = id.source end
    if type(id) ~= "string" or self.sources[id] then return false end
    return not id:match("^suwayomi:")
end

--- The id of a removed source's manga, however it was written: the library
-- can hold one manga twice, as "<slug>" (the source's own id) and as
-- "/manga/<slug>" (Mihon's url, from a backup or a sync).
function App:goneMangaId(entry)
    local id = tostring(entry.manga.id)
    local removed = self:removedSources().get(entry.source)
    local mihon = removed and removed.mihon
    return mihon and mihon.manga_id(id, { title = entry.manga.title }) or id
end

local function count_keys(t)
    local n = 0
    for _, v in pairs(t or {}) do if v then n = n + 1 end end
    return n
end

--- The other library copies of a manga whose source is gone (same source,
-- same manga under another id).
function App:goneTwins(entry)
    local list = {}
    if not self:sourceGone(entry.source) then return list end
    local id = self:goneMangaId(entry)
    for _, other in pairs(self.library) do
        if other ~= entry and other.favorite and other.source == entry.source and self:goneMangaId(other) == id then
            list[#list + 1] = other
        end
    end
    return list
end

--- Library manga whose source is gone, sorted by title; a manga the library
-- holds twice comes once (the copy with more read chapters). The second
-- value maps such an entry to its other copies.
function App:goneEntries()
    local list, twins, first = {}, {}, {}
    for _, entry in pairs(self.library) do
        if entry.favorite and self:sourceGone(entry.source) then
            local key = entry.source .. "\0" .. self:goneMangaId(entry)
            local group = first[key]
            if group then group[#group + 1] = entry else first[key] = { entry } end
        end
    end
    for _, group in pairs(first) do
        table.sort(group, function(a, b)
            local ar, br = count_keys(a.read), count_keys(b.read)
            if ar ~= br then return ar > br end
            return tostring(a.manga.id) < tostring(b.manga.id)
        end)
        local main = table.remove(group, 1)
        list[#list + 1] = main
        if #group > 0 then twins[main] = group end
    end
    table.sort(list, function(a, b)
        local at, bt = (a.manga.title or ""):lower(), (b.manga.title or ""):lower()
        if at ~= bt then return at < bt end
        return self:entryKey(a) < self:entryKey(b)
    end)
    return list, twins
end

--- How many (cached until the library or the sources change).
function App:goneCount()
    if self.gone_count and self.gone_gen == self.lib_gen then return self.gone_count end
    self.gone_count, self.gone_gen = #self:goneEntries(), self.lib_gen
    return self.gone_count
end

-- Manga kept twice ---------------------------------------------------------------
-- The library can hold one manga twice: under a source KomaHon once had
-- built in and under the extension that replaced it (the same Mihon source
-- and url), as two id spellings of a removed source ("<slug>" and
-- "/manga/<slug>", from a restore or a sync), or under a removed source and
-- an installed one it was later added from again. Each such copy showed up
-- in the library with its own read marks and downloads.

--- Title as comparable text (letters and digits, lower case).
function App.titleKey(title)
    return (tostring(title or ""):lower():gsub("[^%w]", ""))
end

--- "<Mihon source id>|<url>": the manga as Mihon (backups, sync) knows it,
-- or nil.
function App:mihonKey(entry)
    local source = type(entry.source) == "string" and entry.source or ""
    local manga = entry.manga or {}
    local sid = source:match("^suwayomi:(%-?%d+)$")
    if sid then return sid .. "|" .. tostring(manga.id) end
    local mihon = type(entry.mihon) == "table" and entry.mihon or nil
    sid = source:match("^mihon:(%-?%d+)$") or (mihon and mihon.source_id ~= nil and tostring(mihon.source_id))
    local url = mihon and mihon.url
    if sid and sid:match("^%-?%d+$") and type(url) == "string" and url ~= "" then return sid .. "|" .. url end
    return nil
end

local function chapter_numbers(entry)
    local numbers = {}
    for _, c in ipairs(entry.chapters or {}) do numbers[tostring(c.id)] = tonumber(c.number) end
    for cid, record in pairs(entry.downloads or {}) do
        if type(record) == "table" and tonumber(record.number) then
            numbers[tostring(cid)] = numbers[tostring(cid)] or tonumber(record.number)
        end
    end
    return numbers
end

--- Move what was read in `from` (read marks, pages, bookmarks, downloads,
-- history, categories, trackers) to `into`, chapter by chapter: by id, else
-- by chapter number. `from` leaves the library; its data stays in its file.
-- Returns false (nothing done) when `into` has no chapter list to map onto.
function App:mergeEntryInto(into, from)
    local have, by_number = {}, {}
    for _, c in ipairs(into.chapters or {}) do
        local cid = tostring(c.id)
        have[cid] = true
        local n = tonumber(c.number)
        if n and not by_number[n] then by_number[n] = cid end
    end
    if next(have) == nil and next(from.read or {}) ~= nil then return false end
    local numbers = chapter_numbers(from)
    local function new_id(cid)
        cid = tostring(cid)
        if have[cid] then return cid end
        local n = numbers[cid]
        return n and by_number[n] or nil
    end
    for _, field in ipairs({ "read", "bookmarks" }) do
        if type(from[field]) == "table" then
            into[field] = into[field] or {}
            for cid, value in pairs(from[field]) do
                local nid = value and new_id(cid)
                if nid then into[field][nid] = true end
            end
        end
    end
    if type(from.last_page) == "table" then
        into.last_page = into.last_page or {}
        for cid, page in pairs(from.last_page) do
            local nid = new_id(cid)
            if nid and not (into.read and into.read[nid])
                and (tonumber(page) or 0) > (tonumber(into.last_page[nid]) or 0) then
                into.last_page[nid] = page
            end
        end
    end
    into.downloads = into.downloads or {}
    for cid, record in pairs(from.downloads or {}) do
        local nid = new_id(cid)
        if nid and into.downloads[nid] == nil and type(record) == "table" then
            into.downloads[nid] = record
            from.downloads[cid] = nil
        end
    end
    if from.history and (not into.history or (from.history.time or 0) > (into.history.time or 0)) then
        local nid = new_id(from.history.chapter_id)
        if nid then into.history = { chapter_id = nid, time = from.history.time, page = from.history.page } end
    end
    local cats = {}
    for _, c in ipairs(into.categories or {}) do cats[c] = true end
    for _, c in ipairs(from.categories or {}) do
        if not cats[c] then
            into.categories = into.categories or {}
            into.categories[#into.categories + 1] = c
            cats[c] = true
        end
    end
    if type(from.trackers) == "table" then
        into.trackers = into.trackers or {}
        for name, link in pairs(from.trackers) do
            if into.trackers[name] == nil then into.trackers[name] = link end
        end
    end
    for _, field in ipairs({ "viewer", "reader_fit", "reader_rotate" }) do
        if into[field] == nil then into[field] = from[field] end
    end
    if from.date_added and (not into.date_added or from.date_added < into.date_added) then
        into.date_added = from.date_added
    end
    from.favorite = false
    App.moved_entries[self:entryKey(from)] = self:entryKey(into)
    if self._count_cache then self._count_cache[into] = nil end
    self:save(from)
    self:save(into)
    return true
end

--- Find library manga kept twice and keep one: the copy whose source works,
-- else the one with more read. Same manga means the same Mihon source and
-- url, two spellings of one removed source's manga, or (only when exactly
-- one of the copies has a source that works) the same title. Copies the
-- reader kept on purpose (Migrate → Copy) are left alone. Returns the
-- number of copies merged.
function App:mergeDuplicates()
    local list = {}
    for key, entry in pairs(self.library) do
        if entry.favorite and type(entry.manga) == "table" and not entry.keep_separate then
            list[#list + 1] = { key = key, entry = entry }
        end
    end
    table.sort(list, function(a, b) return a.key < b.key end)
    local parent = {}
    for i = 1, #list do parent[i] = i end
    local function find(i)
        while parent[i] ~= i do parent[i] = parent[parent[i]]; i = parent[i] end
        return i
    end
    local function union(a, b)
        a, b = find(a), find(b)
        if a ~= b then parent[b] = a end
    end
    local seen = {}
    local function join(i, id)
        if not id then return end
        if seen[id] then union(seen[id], i) else seen[id] = i end
    end
    for i, row in ipairs(list) do
        local entry = row.entry
        join(i, self:mihonKey(entry) and ("m\0" .. self:mihonKey(entry)))
        if self:sourceGone(entry.source) then join(i, "g\0" .. entry.source .. "\0" .. self:goneMangaId(entry)) end
    end
    -- Same title: one copy that works, the others from missing sources.
    local by_title = {}
    for i, row in ipairs(list) do
        local t = App.titleKey(row.entry.manga.title)
        if #t >= 4 then
            by_title[t] = by_title[t] or {}
            table.insert(by_title[t], i)
        end
    end
    for _, idx in pairs(by_title) do
        if #idx > 1 then
            local roots, working = {}, {}
            for _, i in ipairs(idx) do
                local r = find(i)
                roots[r] = true
                if self.sources[list[i].entry.source] then working[r] = true end
            end
            local nroots, nworking = 0, 0
            for r in pairs(roots) do
                nroots = nroots + 1
                if working[r] then nworking = nworking + 1 end
            end
            if nroots > 1 and nworking == 1 then
                local first
                for r in pairs(roots) do
                    if first then union(first, r) else first = r end
                end
            end
        end
    end
    local groups = {}
    for i in ipairs(list) do
        local r = find(i)
        groups[r] = groups[r] or {}
        table.insert(groups[r], list[i])
    end
    local merged = 0
    for _, group in pairs(groups) do
        if #group > 1 then
            table.sort(group, function(a, b)
                local aw, bw = self.sources[a.entry.source] ~= nil, self.sources[b.entry.source] ~= nil
                if aw ~= bw then return aw end
                local ar, br = count_keys(a.entry.read), count_keys(b.entry.read)
                if ar ~= br then return ar > br end
                local ac = self:sourceGone(a.entry.source) and self:goneMangaId(a.entry) == tostring(a.entry.manga.id)
                local bc = self:sourceGone(b.entry.source) and self:goneMangaId(b.entry) == tostring(b.entry.manga.id)
                if ac ~= bc then return ac end
                return a.key < b.key
            end)
            local keeper = group[1]
            for i = 2, #group do
                local other = group[i]
                if self:mergeEntryInto(keeper.entry, other.entry) then
                    merged = merged + 1
                    logger.info("mangalibrary: one manga was in the library twice; kept", keeper.key, "and merged", other.key)
                end
            end
        end
    end
    if merged > 0 then self.gone_count = nil end
    return merged
end

App.GONE_TEXT = "Source not available"
App.MISSING_TEXT = "Source not installed"

--- True when nothing here can load the manga's chapters right now: its
-- source is gone (sourceGone) or a Suwayomi source the server does not run
-- yet. Either way the manga page offers "Install source" or Migrate.
function App:sourceMissing(id)
    if type(id) == "table" then id = id.source end
    return type(id) == "string" and not self.sources[id]
end

--- Whether "Install source" is the way back: the server has an extension
-- for it, or its extension list is not known yet (the tap reads it first).
function App:canInstallSource(id, entry)
    if self:sourceFix(id, entry) then return true end
    local cfg = self:suwayomiConfig()
    return (cfg and cfg.url and self.extensions and not self.extensions:hasFullList()) and true or false
end

--- "Source not installed" when an extension can be installed, "Source not
-- available" when nothing can (then Migrate is the way).
function App:missingText(id, entry)
    return self:canInstallSource(id, entry) and App.MISSING_TEXT or App.GONE_TEXT
end

--- What to say when something needs a source that is missing: two short lines.
function App:goneMessage(id, entry)
    return self:missingText(id, entry) .. ": " .. self:sourceName(id, true, entry)
        .. "\nYour reading and downloads are kept."
end

-- backup.lua, loaded once (it is large); its source registry lives in
-- package.loaded either way.
function App:backupModule()
    if self._backup == nil then
        local ok, Backup = pcall(dofile, HERE .. "backup.lua")
        self._backup = ok and Backup or false
    end
    return self._backup or nil
end

--- What is known of a missing source: { id = Mihon's source id (digits) or
-- nil, name, lang }. `entry` is a library manga of it (a backup or sync
-- keeps the source's name there, and so does adding a manga). Without a
-- stored name, the server's extension list tells it by the id.
function App:goneSourceInfo(source_id, entry)
    local removed = self:removedSources().get(source_id)
    local rm = removed and removed.mihon or {}
    local mihon = entry and entry.mihon or {}
    local id = type(source_id) == "string" and (source_id:match("^mihon:(%-?%d+)$") or source_id:match("^suwayomi:(%-?%d+)$"))
        or (mihon.source_id ~= nil and tostring(mihon.source_id):match("^%-?%d+$") and tostring(mihon.source_id))
        or (rm.id ~= nil and tostring(rm.id):match("^%-?%d+$") and tostring(rm.id)) or nil
    if not id and removed then
        if removed.mihon_id == nil then
            local Backup = self:backupModule()
            local ok, mid = false, nil
            if Backup and rm.name then
                ok, mid = pcall(Backup.sourceId, rm.name, rm.lang or removed.lang or "en", rm.version_id or 1)
            end
            removed.mihon_id = ok and mid or false
        end
        id = removed.mihon_id or nil
    end
    local name = mihon.source_name or (entry and entry.source_name) or rm.name or (removed and removed.name)
    local lang = mihon.lang or (removed and removed.lang) or (entry and entry.manga and entry.manga.lang)
    if (not name or name == "") and id and self.extensions then
        local found = self.extensions:nameForId(id)
        if found then name, lang = found.name, found.lang end
    end
    return { id = id, name = name, lang = lang }
end

--- How a missing source can come back, or nil:
--   { kind = "install", ext = <row of app.extensions:list()>, info = }: the
--     server has an extension for it, not installed yet;
--   { kind = "ready", target = <installed source id>, info = }: the
--     extension that replaced it is installed already.
function App:sourceFix(source_id, entry)
    if type(source_id) ~= "string" or self.sources[source_id] or not self.extensions then return nil end
    local cfg = self:suwayomiConfig()
    if not (cfg and cfg.url) then return nil end
    if not entry then
        for _, e in pairs(self.library) do
            if e.source == source_id then entry = e; break end
        end
    end
    local info = self:goneSourceInfo(source_id, entry)
    if not info.name and not info.id then return nil end
    local target = self.extensions:findSource(self.sources, info.id or "", info)
    if target then return { kind = "ready", target = target, info = info } end
    local ok, ext = pcall(self.extensions.providerFor, self.extensions, info)
    if ok and ext then return { kind = "install", ext = ext, info = info } end
    return nil
end

--- The extension of the Suwayomi server (a row of app.extensions:list(), not
-- installed yet) that provides a missing source, or nil.
function App:sourceProvider(source_id, entry)
    local fix = self:sourceFix(source_id, entry)
    return fix and fix.ext or nil
end

--- Extensions of the server that bring back sources of library manga (the
-- ones "Install source" would install), without duplicates: a list of rows of
-- app.extensions:list(). Empty without a server or a full extension list.
function App:missingExtensions()
    local list, seen, checked, counts = {}, {}, {}, {}
    if not (self.extensions and self.extensions:hasFullList()) then return list, counts end
    for _, entry in pairs(self.library) do
        local id = entry.favorite and entry.source
        if type(id) == "string" and not self.sources[id] and not self:isMergedSource(id, entry) then
            if checked[id] == nil then
                local ok, fix = pcall(self.sourceFix, self, id, entry)
                checked[id] = ok and fix and fix.kind == "install" and fix.ext or false
                if checked[id] and not seen[fix.ext.id] then
                    seen[fix.ext.id] = true
                    list[#list + 1] = fix.ext
                end
            end
            local ext = checked[id]
            if ext then counts[ext.id] = (counts[ext.id] or 0) + 1 end
        end
    end
    table.sort(list, function(a, b) return (a.name or ""):lower() < (b.name or ""):lower() end)
    return list, counts
end

--- Mihon's "merged source" (id 6969): a pseudo-source that joins several
-- entries into one. It has no extension to install.
function App:isMergedSource(id, entry)
    local digits = type(id) == "string" and id:match("^%a+:(%-?%d+)$")
    if digits == "6969" then return true end
    local name = entry and (entry.source_name or (entry.mihon and entry.mihon.source_name))
    return type(name) == "string" and name:lower():gsub("[%s_%-]", "") == "mergedsource"
end

--- Library manga whose source is missing and that no extension of the server
-- brings back: { { name =, count = } }, most manga first. Without Mihon's
-- merged source.
function App:unavailableSources()
    local by_id, list = {}, {}
    if not (self.extensions and self.extensions:hasFullList()) then return list end
    for _, entry in pairs(self.library) do
        local id = entry.favorite and entry.source
        if type(id) == "string" and not self.sources[id] and not self:isMergedSource(id, entry) then
            local row = by_id[id]
            if not row then
                local ok, fix = pcall(self.sourceFix, self, id, entry)
                row = { skip = ok and fix ~= nil, name = self:sourceName(id, true, entry), count = 0 }
                by_id[id] = row
                if not row.skip then list[#list + 1] = row end
            end
            row.count = row.count + 1
        end
    end
    table.sort(list, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.name:lower() < b.name:lower()
    end)
    return list
end

--- Install every extension of missingExtensions() on the server, one after
-- the other. progress(done, total, name) before each; cb(err, installed,
-- failed) at the end (failed: { "name: why" }). Manga of the sources work
-- again as soon as the sources are loaded.
function App:installMissingSources(progress, cb, only)
    if self.getting_source then return cb("An extension is being installed already") end
    local todo = only or self:missingExtensions()
    if #todo == 0 then return cb(nil, 0, {}) end
    self.getting_source = true
    local failed, installed = {}, 0
    local function step(i)
        if i > #todo then
            self.getting_source = nil
            self.extensions:invalidate()
            self.ui_gen = (self.ui_gen or 0) + 1
            pcall(self.applyMissingAliases, self)
            return cb(nil, installed, failed)
        end
        if progress then progress(i, #todo, todo[i].name) end
        self.extensions:install(todo[i], function(err)
            if err then failed[#failed + 1] = tostring(todo[i].name) .. ": " .. tostring(err):sub(1, 80)
            else installed = installed + 1 end
            step(i + 1)
        end)
    end
    step(1)
end

-- Manga of a missing source whose extension is installed now: the source's
-- old id becomes another name of the installed source (like "Install source").
function App:applyMissingAliases()
    local aliases = self.settings:readSetting("source_aliases") or {}
    local changed = false
    for _, entry in pairs(self.library) do
        local id = entry.favorite and entry.source
        if type(id) == "string" and not self.sources[id] and not aliases[id] then
            local fix = self:sourceFix(id, entry)
            if fix and fix.kind == "ready" and fix.target then aliases[id] = fix.target; changed = true end
        end
    end
    if changed then
        self.settings:saveSetting("source_aliases", aliases)
        self:saveSettings()
        self:applyAliases()
    end
end

--- "Install source": bring a missing source back, on the server (Wi-Fi is
-- brought up when needed; the extension list is read first when it is not
-- known here). cb(err, kind, ext, moved) with kind:
--   "alias"   the manga work again as they are (the source is installed, or
--             its old id is now another name of the installed source);
--   "moved"   a manga of a source KomaHon once had built in was moved to the
--             extension that replaced it, with everything read: `moved` is
--             its new library entry;
--   "migrate" the extension is installed but the manga must be picked again
--             with Migrate;
--   "none"    the server has nothing for it.
function App:getSource(source_id, entry, cb)
    if self.getting_source then return cb("An extension is being installed already") end
    self:online(function()
        self.extensions:ensureList(function()
            local fix = self:sourceFix(source_id, entry)
            if not fix then return cb(nil, "none") end
            local info = fix.info
            local function finish(ext)
                self.ui_gen = (self.ui_gen or 0) + 1
                if self.sources[source_id] then return cb(nil, "alias", ext) end
                local target = self.extensions:findSource(self.sources, info.id or "", info)
                if not target then return cb(nil, "migrate", ext) end
                if self:removedSources().get(source_id) then
                    if not entry then return cb(nil, "migrate", ext) end
                    return self:convertGone(entry, target, function(err, moved)
                        if err then
                            logger.warn("mangalibrary: could not move the manga to", target, err)
                            return cb(nil, "migrate", ext)
                        end
                        cb(nil, "moved", ext, moved)
                    end)
                end
                local aliases = self.settings:readSetting("source_aliases") or {}
                aliases[source_id] = target
                self.settings:saveSetting("source_aliases", aliases)
                self:saveSettings()
                self:applyAliases()
                cb(nil, "alias", ext)
            end
            if fix.kind == "ready" then
                return finish({ name = self:sourceName(fix.target, true) })
            end
            local ext = fix.ext
            self.getting_source = true
            -- Stays up until the install is over (a toast would vanish).
            local close = self:working("Installing " .. tostring(ext.name) .. "…")
            self.extensions:install(ext, function(err)
                close()
                self.getting_source = nil
                self.extensions:invalidate()
                if err then return cb(err, nil, ext) end
                finish(ext)
            end)
        end, { ask = true })
    end, { declined = function() cb("Wi-Fi is off.") end })
end

-- Library keys of manga moved to another source by "Install source": a manga
-- page still showing the old one switches to the new one.
App.moved_entries = {}

--- Move a manga of a source KomaHon once had built in (removedsources.lua)
-- to the installed extension that replaced it. Its Mihon mapping gives the
-- extension's urls, so read marks, bookmarks, pages, downloads and history
-- carry over by chapter (by number where the ids do not match), with
-- categories, trackers and the reader mode. The source is searched for the
-- title first, which gives the exact url it uses. Its other library copies
-- (goneTwins) count too; the old entries leave the library. cb(err, new).
function App:convertGone(entry, target_id, cb)
    local removed = self:removedSources().get(entry.source)
    local map = removed and removed.mihon
    local source = self.sources[target_id]
    if not (map and source and source.chapters) then return cb("This manga cannot be moved automatically") end
    local our_id = self:goneMangaId(entry)
    local guess = map.manga_url(our_id, entry.manga)
    local title = entry.manga.title
    return self:job(function(http)
        local id = guess
        if source.search and title and title ~= "" then
            local ok, res = pcall(source.search, source, http, title, 1)
            for _, item in ipairs(ok and type(res) == "table" and res.items or {}) do
                if item.id ~= nil and map.manga_id(tostring(item.id)) == our_id then id = tostring(item.id); break end
            end
        end
        local manga = { id = id, title = title }
        local details
        if source.details then
            local ok, value = pcall(source.details, source, http, manga)
            if ok and type(value) == "table" then details = value end
        end
        local chapters = source:chapters(http, manga)
        return { id = id, details = details, chapters = chapters, suwayomi_id = manga.suwayomi_id }
    end, function(result)
        if type(result.chapters) ~= "table" or #result.chapters == 0 then
            return cb("The source lists no chapters for this manga")
        end
        local new = self:entry(target_id, { id = result.id, title = title })
        for k, v in pairs(entry.manga) do
            if k ~= "id" and k ~= "url" and new.manga[k] == nil then new.manga[k] = v end
        end
        if result.suwayomi_id then new.manga.suwayomi_id = result.suwayomi_id end
        self:mergeFetched(new, result.details, result.chapters)
        local have, by_number = {}, {}
        for _, c in ipairs(new.chapters or {}) do
            local cid = tostring(c.id)
            have[cid] = true
            local n = tonumber(c.number)
            if n and not by_number[n] then by_number[n] = cid end
        end
        local olds = { entry }
        for _, twin in ipairs(self:goneTwins(entry)) do olds[#olds + 1] = twin end
        for _, old in ipairs(olds) do
            local numbers = {}
            for _, c in ipairs(old.chapters or {}) do numbers[tostring(c.id)] = tonumber(c.number) end
            for cid, record in pairs(old.downloads or {}) do
                if type(record) == "table" and tonumber(record.number) then
                    numbers[tostring(cid)] = numbers[tostring(cid)] or tonumber(record.number)
                end
            end
            local function new_id(cid)
                cid = tostring(cid)
                if have[cid] then return cid end
                local url = map.chapter_url(cid, nil, { manga_id = our_id })
                if url and have[url] then return url end
                local n = numbers[cid]
                return n and by_number[n] or nil
            end
            for _, field in ipairs({ "read", "bookmarks", "last_page" }) do
                if type(old[field]) == "table" then
                    new[field] = new[field] or {}
                    for cid, value in pairs(old[field]) do
                        local nid = value and new_id(cid)
                        if nid and new[field][nid] == nil then new[field][nid] = value end
                    end
                end
            end
            new.downloads = new.downloads or {}
            for cid, record in pairs(old.downloads or {}) do
                local nid = new_id(cid)
                if nid and new.downloads[nid] == nil then
                    new.downloads[nid] = record
                    old.downloads[cid] = nil
                end
            end
            if old.history and not new.history then
                local nid = new_id(old.history.chapter_id)
                if nid then
                    new.history = { chapter_id = nid, time = old.history.time, page = old.history.page }
                end
            end
            if not new.categories or #new.categories == 0 then new.categories = old.categories end
            if not new.trackers or next(new.trackers) == nil then new.trackers = old.trackers end
            new.viewer = new.viewer or old.viewer
            if old.date_added and (not new.date_added or old.date_added < new.date_added) then
                new.date_added = old.date_added
            end
        end
        new.source_name = source.name
        self:setFavorite(new, true)
        local new_key = self:entryKey(new)
        for _, old in ipairs(olds) do
            old.favorite = false
            App.moved_entries[self:entryKey(old)] = new_key
            self:save(old)
        end
        self:save(new)
        self:notifyTop("source")
        cb(nil, new)
    end, function(err) cb(err) end, { timeout = 180 })
end

--- Say a source is missing, and offer the way back: "Install source" when the
-- server has it (or its extension list is not known yet, which the tap
-- reads first), else Migrate. on_alias(moved) runs when the manga work
-- again (moved: the manga's new entry, when it moved), on_migrate() when they
-- have to be picked again in another source.
function App:goneNotice(entry, on_alias, on_migrate, prefix)
    local text = (prefix or "") .. self:goneMessage(entry.source, entry)
    local function migrate()
        if on_migrate then on_migrate() else self:open("migrate", { entry = entry }) end
    end
    if self:canInstallSource(entry.source, entry) then
        return self:confirm(text, "Install source", function()
            self:offerGetSource(entry, on_alias, on_migrate)
        end)
    end
    self:confirm(text, "Migrate", migrate)
end

function App:offerGetSource(entry, on_alias, on_migrate, on_fail)
    self:getSource(entry.source, entry, function(err, kind, ext, moved)
        if err then
            self:message("Could not install the source:\n" .. tostring(err))
            if on_fail then on_fail() end
            return
        end
        if kind == "none" then
            return self:confirm(self:sourceName(entry.source, true, entry) .. " is not on the server.\n"
                .. "Move the manga to another source?", "Migrate", function()
                    if on_migrate then on_migrate() else self:open("migrate", { entry = entry }) end
                end, on_fail)
        end
        if kind == "alias" or kind == "moved" then
            self:toast("Installed " .. tostring(ext.name))
            if on_alias then on_alias(moved) end
        else
            self:message("Installed " .. tostring(ext.name) .. ".\nPick this manga in it with Migrate to carry over what you read.")
            if on_migrate then on_migrate() end
        end
    end)
end

-- Suwayomi server ----------------------------------------------------------
-- The server in use: the reader's own (settings key `suwayomi`), else the
-- KomaHon server from the build config. Returns cfg (nil: none), shared.
function App:suwayomiConfig()
    -- Asked while drawing (manga page, Browse): the module is read once.
    if not self._suwayomi_module then self._suwayomi_module = dofile(HERE .. "suwayomi.lua") end
    return self._suwayomi_module.config(self.settings)
end

--- True when the KomaHon server is in use. It is the same server for
-- everybody: its repos, settings and installed extensions cannot be changed.
function App:suwayomiShared()
    local _, shared = self:suwayomiConfig()
    return shared
end

--- "KomaHon server" or the address of the reader's own server.
function App:suwayomiLabel()
    local cfg, shared = self:suwayomiConfig()
    if not cfg then return "Not connected" end
    if shared then return "KomaHon server" end
    return cfg.url
end

--- Use another server: `cfg` = { url=, username=, password=, auth_mode= },
-- or nil for the KomaHon server. What was cached from the old server
-- (sources, extensions, repos) is dropped when the address changes.
function App:setSuwayomiServer(cfg)
    local before = self:suwayomiConfig()
    if type(cfg) == "table" and next(cfg) then self.settings:saveSetting("suwayomi", cfg)
    else self.settings:delSetting("suwayomi") end
    local after = self:suwayomiConfig()
    if (before and before.url) ~= (after and after.url) then
        for _, key in ipairs({ "suwayomi_sources", "suwayomi_extensions", "suwayomi_repos", "repo_index_checked" }) do
            self.settings:delSetting(key)
        end
        if self.extensions then self.extensions:dropCache() end
    end
    self:saveSettings()
    self:loadSources()
    if self.extensions then self.extensions:invalidate() end
end

function App:registerMihon(source)
    local ok, Backup = pcall(dofile, HERE .. "backup.lua")
    if ok and Backup.registerSource then pcall(Backup.registerSource, source) end
end

-- "Remove from my list" (Browse -> Extensions): on the shared server an
-- extension cannot be uninstalled, so the reader hides it on this device.
-- Setting hidden_extensions = { [package] = name }. A hidden extension's
-- sources leave Browse, global search and the Migrate targets; manga of the
-- library from it still open, read and download (self.sources keeps them).
function App:hiddenExtensions()
    local hidden = self.settings:readSetting("hidden_extensions")
    return type(hidden) == "table" and hidden or {}
end
function App:sourceHidden(source)
    return type(source) == "table" and source.pkg ~= nil and self:hiddenExtensions()[source.pkg] ~= nil
end
function App:setExtensionHidden(pkg, name, hide)
    local hidden = {}
    for k, v in pairs(self:hiddenExtensions()) do hidden[k] = v end
    hidden[pkg] = hide and (name or pkg) or nil
    self.settings:saveSetting("hidden_extensions", next(hidden) and hidden or nil)
    self.settings:flush()
end

function App:sourceList()
    local list = {}
    for _, source in pairs(self.sources) do
        if not source.alias_of and not self:sourceHidden(source) then list[#list + 1] = source end
    end
    table.sort(list, function(a, b)
        if (a.lang or "") ~= (b.lang or "") then return (a.lang or "") < (b.lang or "") end
        return a.name:lower() < b.name:lower()
    end)
    return list
end
function App:source(id) return self.sources[id] end
-- plain = true: just the name, without "(not available)". entry: a library
-- manga of that source (its stored source name is used first).
function App:sourceName(id, plain, entry)
    local source = self.sources[id]
    if source then return source.name end
    local name
    if self:isMergedSource(id, entry) then name = "Merged source (Mihon)" end
    local removed = not name and self:removedSources().get(id)
    if removed then name = removed.name end
    local function stored(e)
        local n = e.source_name or (e.mihon and e.mihon.source_name)
        if type(n) ~= "string" or n == "" or n:match("^%-?%d+$") then return nil end
        return n
    end
    if not name and type(entry) == "table" and entry.source == id then name = stored(entry) end
    local digits = type(id) == "string" and id:match("^%a+:(%-?%d+)$")
    if not name and digits then
        -- The name a backup, a sync or adding the manga stored.
        -- (The same source can be stored as "mihon:", "suwayomi:"...)
        for _, e in pairs(self.library) do
            local other = type(e.source) == "string" and e.source:match("^%a+:(%-?%d+)$")
            if other == digits then
                name = stored(e)
                if name then break end
            end
        end
        -- Else a name remembered from a backup or the server's list.
        if not name then
            local known = self.settings:readSetting("source_names")
            if type(known) == "table" then
                name = known[id] or known["suwayomi:" .. digits] or known["mihon:" .. digits]
            end
        end
        local found = not name and self.extensions and self.extensions:nameForId(digits)
        if found then name = found.name end
        -- Nothing knows it: the end of the source's number tells them apart.
        name = name or ("Source " .. digits:sub(-4))
    end
    name = name or tostring(id)
    if plain or self:isMergedSource(id, entry) then return name end
    return name .. (self:sourceGone(id) and " (not available)" or " (not installed)")
end

--- Remember the names of library sources that are not installed, as the
-- server's extension list gives them (setting source_names), so they show
-- without the list too. Run after the list was read.
function App:rememberSourceNames()
    local known = self.settings:readSetting("source_names")
    known = type(known) == "table" and known or {}
    local changed = false
    for _, entry in pairs(self.library) do
        local id = entry.source
        if type(id) == "string" and not self.sources[id] and not known[id] then
            local digits = id:match("^%a+:(%-?%d+)$")
            local found = digits and self.extensions:nameForId(digits)
            if found and found.name then known[id] = found.name; changed = true end
        end
    end
    if changed then
        self.settings:saveSetting("source_names", known)
        self:saveSettings()
    end
end

--- Remember source names a backup carries: names = { [mihon source id
-- (digits)] = name }. Kept until the real source or a list knows better.
function App:rememberSourceNamesFrom(names)
    local known = self.settings:readSetting("source_names")
    known = type(known) == "table" and known or {}
    local changed = false
    for digits, name in pairs(names or {}) do
        digits = tostring(digits)
        if digits:match("^%-?%d+$") and type(name) == "string" and name ~= "" and not name:match("^%-?%d+$")
            and not self:isMergedSource("mihon:" .. digits, { source_name = name }) then
            for _, prefix in ipairs({ "suwayomi:", "mihon:" }) do
                if known[prefix .. digits] ~= name then known[prefix .. digits] = name; changed = true end
            end
        end
    end
    if changed then
        self.settings:saveSetting("source_names", known)
        self:saveSettings()
    end
end

-- Library ------------------------------------------------------------------
function App.key(source_id, manga_id) return source_id .. ":" .. tostring(manga_id) end

function App:entry(source_id, manga, create)
    local key = App.key(source_id, manga.id)
    local entry = self.library[key]
    if not entry and create ~= false then
        entry = { source = source_id, manga = {}, downloads = {}, read = {}, favorite = false,
            fetched = {} }
        self.library[key] = entry
    end
    if entry then
        for k, v in pairs(manga) do
            if v ~= nil and v ~= "" and (k ~= "title" or not entry.manga.title) then entry.manga[k] = v end
        end
        entry.manga.id = manga.id
    end
    return entry, key
end
function App:lookup(key) return self.library[key] end
function App:entryKey(entry) return App.key(entry.source, entry.manga.id) end

function App:setFavorite(entry, value)
    entry.favorite = value and true or false
    if not value then entry.keep_updated = nil end
    if value then
        -- The source's name stays known when the source is not installed
        -- some day (another server, a removed extension).
        local source = self.sources[entry.source]
        if source and source.name and not source.alias_of then entry.source_name = source.name end
        entry.date_added = entry.date_added or now()
        -- Chapters already known are not "new" updates.
        entry.fetched = entry.fetched or {}
        for _, chapter in ipairs(entry.chapters or {}) do
            entry.fetched[tostring(chapter.id)] = entry.fetched[tostring(chapter.id)] or 0
        end
    end
    self:save(entry)
end

function App:favorites(category)
    local list = {}
    for key, entry in pairs(self.library) do
        if entry.favorite then
            entry._key = key
            if not category then list[#list + 1] = entry
            elseif category == "" then
                if not entry.categories or #entry.categories == 0 then list[#list + 1] = entry end
            else
                for _, name in ipairs(entry.categories or {}) do
                    if name == category then list[#list + 1] = entry; break end
                end
            end
        end
    end
    return list
end

function App:isDownloaded(entry, chapter_id)
    local record = entry.downloads and entry.downloads[tostring(chapter_id)]
    if not (record and record.path) then return nil end
    if lfs.attributes(record.path, "mode") == "file" then return record end
    -- Stored under the other spelling of the Kobo folder ("Manga", ".Manga"):
    -- the file is found there and the path corrected.
    local other = App.otherKoboPath(record.path)
    if other and lfs.attributes(other, "mode") == "file" then
        record.path = other
        self:save(entry)
        return record
    end
    return nil
end
-- Unread and read chapters of a manga. Counted once and kept until its
-- chapter list, read marks or scanlator filter change: the library asks for
-- every manga (filters, sorting, badges), and counting needs the chapter
-- list, which is in a file.
function App:_counts(entry)
    local cache = self._count_cache
    if not cache then
        cache = setmetatable({}, { __mode = "k" })
        self._count_cache = cache
    end
    local marks = 0
    for _, v in pairs(entry.read or {}) do if v then marks = marks + 1 end end
    local gen = self.store:gen(entry)
    local excluded = entry.mihon and entry.mihon.excluded_scanlators
    local c = cache[entry]
    if c and c.gen == gen and c.marks == marks and c.read_table == entry.read and c.excluded == excluded then
        return c
    end
    local unread, read = 0, 0
    local hidden = self:excludedScanlators(entry)
    local list = self.store:quietly(function() return entry.chapters end)
    for _, chapter in ipairs(list or {}) do
        if entry.read and entry.read[tostring(chapter.id)] then
            read = read + 1
        elseif not self:scanlatorHidden(entry, chapter, hidden) then
            unread = unread + 1
        end
    end
    c = { gen = gen, marks = marks, read_table = entry.read, excluded = excluded, unread = unread, read = read }
    cache[entry] = c
    return c
end
function App:unreadCount(entry)
    return self:_counts(entry).unread
end
-- Cover fields for an entry, as the cover cache expects them. Library manga
-- keep their covers; a downloaded chapter's first page stands in when the
-- cover cannot be fetched.
function App:coverItem(entry, item)
    item = item or {}
    local manga = entry.manga or {}
    item.cover_url, item.cover_headers = manga.cover_url, manga.cover_headers
    item.cover_keep = entry.favorite and true or nil
    local key = self:entryKey(entry)
    item.cover_alt = key and ("entry:" .. key) or nil
    -- The chapter fallback only matters while the real cover is missing.
    if self.covers:realPath(item.cover_url) then item.cover_cbz = nil; return item end
    local best, best_n
    for id, record in pairs(entry.downloads or {}) do
        if type(record) == "table" and record.path and self:isDownloaded(entry, id) then
            local chapter = self:chapterById(entry, id)
            local n = tonumber(chapter and chapter.number) or math.huge
            if not best or n < best_n then best, best_n = record.path, n end
        end
    end
    item.cover_cbz = best
    return item
end

function App:coverPath(entry)
    local key = self:entryKey(entry)
    local custom = key and self.covers:customPath("entry:" .. key)
    if custom then return custom end
    return self.covers:path(entry.manga and entry.manga.cover_url, key and ("entry:" .. key) or nil)
end

-- "Use this page as cover": page `page` of the downloaded chapter at `cbz`.
function App:setCoverFromPage(entry, cbz, page)
    local key = self:entryKey(entry)
    if not key then return false, "This manga has no id yet." end
    return self.covers:setCustom("entry:" .. key, cbz, page)
end

function App:clearCustomCover(entry)
    local key = self:entryKey(entry)
    return key and self.covers:clearCustom("entry:" .. key) or false
end

function App:hasCustomCover(entry)
    local key = self:entryKey(entry)
    return key and self.covers:customPath("entry:" .. key) and true or false
end

function App:applyColorCovers()
    CoverCache.color = self:pref("color_covers") == true
end

-- Library covers still missing, for the cover cache's background batches.
function App:missingCovers(limit)
    local out, repair = {}, {}
    for _, entry in pairs(self.library) do
        if entry.favorite and entry.manga then
            local item = self:coverItem(entry)
            if self.covers:wants(item) then
                out[#out + 1] = item
                if #out >= limit then break end
            elseif not self.covers:realPath(item.cover_url) and not self.covers:altPath(item.cover_alt)
                and (type(item.cover_url) ~= "string" or item.cover_url == "" or self.covers:gaveUp(item.cover_url)) then
                repair[#repair + 1] = entry
            end
        end
    end
    if #repair > 0 then self:repairCovers(repair) end
    return out
end

--- A library manga with no cover address (a backup or sync without one, a
-- server that had not fetched the thumbnail yet), or whose address failed
-- every retry (the cache gave up): ask its source for the details again; the
-- address in them (the server's thumbnail) replaces the old one. One manga
-- at a time, each once per start (and again after "Clear cover cache").
function App:repairCovers(entries)
    if self.cover_repairing or not self:isOnline() then return end
    self.cover_repair_tried = self.cover_repair_tried or {}
    local entry, source
    for _, e in ipairs(entries) do
        local key = self:entryKey(e)
        source = self.sources[e.source]
        if key and not self.cover_repair_tried[key] and source and source.details then entry = e; break end
    end
    if not entry then return end
    self.cover_repair_tried[self:entryKey(entry)] = true
    self.cover_repairing = true
    local old = entry.manga.cover_url
    logger.info("mangalibrary: cover repair:", entry.manga.title)
    self:job(function(http)
        local ok, value = pcall(source.details, source, http, { id = entry.manga.id, title = entry.manga.title,
            url = entry.manga.url, suwayomi_id = entry.manga.suwayomi_id })
        return ok and type(value) == "table" and { cover_url = value.cover_url, cover_headers = value.cover_headers } or {}
    end, function(result)
        self.cover_repairing = nil
        local url = type(result.cover_url) == "string" and result.cover_url ~= "" and result.cover_url or nil
        if url and url ~= old then
            entry.manga.cover_url, entry.manga.cover_headers = url, result.cover_headers or entry.manga.cover_headers
            self:save(entry)
            self.covers:forgive(old)
            self.covers:start({ self:coverItem(entry) })
        end
        self:repairCovers(entries)
    end, function() self.cover_repairing = nil end, { timeout = 60 })
end

-- Kept downloads only: chapters read online (record.temporary) don't count.
function App:downloadedCount(entry)
    local count = 0
    for id, record in pairs(entry.downloads or {}) do
        if not record.temporary and self:isDownloaded(entry, id) then count = count + 1 end
    end
    return count
end

function App:isKept(entry, chapter_id)
    local record = self:isDownloaded(entry, chapter_id)
    return record and not record.temporary and record or nil
end

-- A chapter read online or preloaded becomes a download that stays.
function App:keepDownload(entry, chapter_id)
    local record = self:isDownloaded(entry, chapter_id)
    if not (record and (record.temporary or record.preloaded)) then return false end
    record.temporary, record.preloaded, record.expires = nil, nil, nil
    self:save(entry)
    return true
end

-- Delete a chapter file and what KOReader keeps for it: the .sdr sidecar
-- folder (last page, settings), its History entry, and the manga's folder
-- once it is empty. Returns true when the file itself was removed.
function App.removeChapterFile(path)
    local ok = os.remove(path) and true or false
    local sdr = path:gsub("%.[^./]+$", "") .. ".sdr"
    if lfs.attributes(sdr, "mode") == "directory" then
        pcall(function() require("ffi/util").purgeDir(sdr) end)
    end
    pcall(function() require("readhistory"):removeItemByPath(path) end)
    -- The manga's folder goes once empty (never the download folder itself).
    local folder = path:match("^(.*)/[^/]+$")
    local app = package.loaded["mangalibrary.app_instance"]
    local root = app and app.settings and app:downloadDir()
    if folder and root and folder ~= root and folder ~= root:gsub("/$", "") then lfs.rmdir(folder) end
    return ok
end

-- Keep the settings folder from growing with everything ever browsed, like
-- Mihon's "clear database": a manga that is not in the library and has
-- nothing of the reader's (downloads, read marks, history, trackers,
-- bookmarks, categories) is forgotten. Opening it again fetches it again.
-- Also drops "read online" previews left by a crash. Runs at start-up.
function App:pruneStorage()
    local function empty(t) return type(t) ~= "table" or next(t) == nil end
    local queued = {}
    for _, item in ipairs(self.queue and self.queue.items or {}) do
        if item.manga and item.source_id then queued[App.key(item.source_id, item.manga.id)] = true end
    end
    local forgotten = 0
    for key, entry in pairs(self.library) do
        if not entry.favorite and not queued[key] and empty(entry.downloads) and empty(entry.read)
            and entry.history == nil and empty(entry.trackers) and empty(entry.bookmarks)
            and empty(entry.categories) and not entry.mihon then
            self.library[key] = nil
            self.dirty_keys = self.dirty_keys or {}
            self.dirty_keys[key] = true
            forgotten = forgotten + 1
        end
    end
    if forgotten > 0 then
        logger.info("mangalibrary: forgot", forgotten, "browsed manga that are not in the library")
        self:_scheduleFlush()
    end
    local dir = DataStorage:getDataDir() .. "/cache/mangalibrary-stream"
    if lfs.attributes(dir, "mode") == "directory" then
        local Stream = dofile(HERE .. "stream.lua")
        for name in lfs.dir(dir) do
            if name:match("%.cbz$") or name:match("%.part$") then Stream.removePreview(dir .. "/" .. name) end
        end
    end
end

-- Page checkpoints (".<chapter>.pages" folders) of downloads that were
-- cancelled or dropped from the queue and never finished stay on the card.
-- Remove those untouched for 3 days that no queued job still needs. Runs
-- in a background job (walks the download folder).
function App:pruneWorkingDirs()
    local Download = dofile(HERE .. "download.lua")
    local root = self:downloadDir():gsub("/+$", "")
    local needed = {}
    for _, item in ipairs(self.queue and self.queue.items or {}) do
        if item.status ~= "done" and item.manga and item.chapter and item.source_id then
            local ok, _, _, working = pcall(Download.paths, root, item.source_id, item.manga, item.chapter)
            if ok and working then needed[working] = true end
        end
    end
    local cutoff = os.time() - 3 * 86400
    self:job(function()
        local removed = 0
        local function sweep(dir, depth)
            local ok, iter, state = pcall(lfs.dir, dir)
            if not ok then return end
            for name in iter, state do
                if name ~= "." and name ~= ".." then
                    local path = dir .. "/" .. name
                    local attr = lfs.attributes(path)
                    if attr and attr.mode == "directory" then
                        if name:match("^%..+%.pages$") then
                            if not needed[path] and (attr.modification or 0) < cutoff then
                                for f in lfs.dir(path) do
                                    if f ~= "." and f ~= ".." then os.remove(path .. "/" .. f) end
                                end
                                if lfs.rmdir(path) then removed = removed + 1 end
                            end
                        elseif depth < 3 and name:sub(1, 1) ~= "." then
                            sweep(path, depth + 1)
                        end
                    end
                end
            end
        end
        sweep(root, 1)
        return removed
    end, function(removed)
        if (removed or 0) > 0 then logger.info("mangalibrary: removed", removed, "abandoned partial downloads") end
    end, function() end)
end

-- Covers in keep/ for manga no longer in the library.
function App:pruneCovers()
    local wanted = {}
    for key, entry in pairs(self.library) do
        if entry.favorite and entry.manga then
            wanted[#wanted + 1] = entry.manga.cover_url
            wanted[#wanted + 1] = "entry:" .. key
            wanted[#wanted + 1] = "custom:entry:" .. key
        end
    end
    -- Nothing in the library (not loaded, or a fresh start): touch nothing.
    if #wanted == 0 then return end
    local removed = self.covers:pruneKept(wanted)
    if removed > 0 then logger.info("mangalibrary: removed", removed, "covers of manga no longer in the library") end
end

-- Remove chapters read online and preloaded chapters whose day is over
-- (never the open one).
function App:pruneTemporary()
    local t = os.time()
    for key, entry in pairs(self.library) do
        local changed = false
        for id, record in pairs(entry.downloads or {}) do
            if type(record) == "table" and (record.temporary or record.preloaded)
                and (tonumber(record.expires) or 0) < t
                and not (self.reading and self.reading.key == key and self.reading.chapter_id == id) then
                if record.path then App.removeChapterFile(record.path) end
                entry.downloads[id] = nil
                changed = true
            end
        end
        if changed then self:save(entry) end
    end
end
function App:readCount(entry)
    -- No read marks: nothing to count, and no chapter list to read.
    if not entry.read or next(entry.read) == nil then return 0 end
    return self:_counts(entry).read
end

-- Mihon orders chapters by source order; we sort by number, then upload date.
function App.sortChapters(chapters, desc)
    local rows = {}
    for index, chapter in ipairs(chapters or {}) do rows[#rows + 1] = { c = chapter, i = index } end
    table.sort(rows, function(a, b)
        local an, bn = tonumber(a.c.number), tonumber(b.c.number)
        if an and bn and an ~= bn then return an < bn end
        if an and not bn then return true end
        if bn and not an then return false end
        -- The same number twice (a special, another group): the source's order.
        local ao, bo = tonumber(a.c.source_order), tonumber(b.c.source_order)
        if ao and bo and ao ~= bo then return ao < bo end
        local ad, bd = tonumber(a.c.date_upload) or 0, tonumber(b.c.date_upload) or 0
        if ad ~= bd then return ad < bd end
        return a.i > b.i -- sources usually list newest first
    end)
    local out = {}
    if desc then
        for i = #rows, 1, -1 do out[#out + 1] = rows[i].c end
    else
        for _, row in ipairs(rows) do out[#out + 1] = row.c end
    end
    return out
end

--- Which of the new chapters `fresh` the automatic download queues: the
-- unread ones after the last chapter read (by number), oldest first.
-- A series read to its end gets nothing for a chapter list that was
-- re-read with other ids, and an older chapter that turns up is not fetched.
function App.newToDownload(entry, fresh)
    local read, numbers = entry.read or {}, {}
    for _, chapter in ipairs(entry.chapters or {}) do numbers[tostring(chapter.id)] = tonumber(chapter.number) end
    local last
    for id, done in pairs(read) do
        local n = done and numbers[tostring(id)]
        if n and (not last or n > last) then last = n end
    end
    local list = {}
    for _, chapter in ipairs(App.sortChapters(fresh, false)) do
        local n = tonumber(chapter.number)
        local downloaded = (entry.downloads or {})[tostring(chapter.id)]
        if not read[tostring(chapter.id)] and not downloaded and not (last and n and n <= last) then
            list[#list + 1] = chapter
        end
    end
    return list
end

function App:markRead(entry, ids, value, opts)
    entry.read = entry.read or {}
    entry.read_manual = entry.read_manual or {}
    for _, id in ipairs(ids) do
        id = tostring(id)
        -- Finished, or finished and now unread again: the chapter starts at
        -- page 1. (An unfinished chapter marked unread keeps its page.)
        if entry.last_page and (value or entry.read[id]) then entry.last_page[id] = nil end
        entry.read[id] = value or nil
        entry.read_manual[id] = value and true or false
        -- A preloaded chapter stays one more day once it was read.
        local record = entry.downloads and entry.downloads[id]
        if value and type(record) == "table" and record.preloaded then
            record.expires = math.min(tonumber(record.expires) or math.huge, os.time() + Queue.PRELOAD_READ_SECONDS)
        end
    end
    self:save(entry)
    if value then self:onChaptersRead(entry, ids, opts) end
end
function App:toggleBookmark(entry, ids, value)
    entry.bookmarks = entry.bookmarks or {}
    for _, id in ipairs(ids) do entry.bookmarks[tostring(id)] = value or nil end
    self:save(entry)
end

-- Trackers and delete-after-read hook for chapters marked read anywhere.
function App:onChaptersRead(entry, ids, opts)
    if self:pref("tracker_auto_update") and entry.trackers and next(entry.trackers) then
        local highest
        for _, chapter in ipairs(entry.chapters or {}) do
            if entry.read[tostring(chapter.id)] and tonumber(chapter.number) then
                highest = math.max(highest or 0, math.floor(tonumber(chapter.number)))
            end
        end
        if highest then self:updateTrackers(entry, highest) end
    end
    -- Only chapters finished in the reader are deleted (never bulk mark-read).
    if tonumber(self:pref("keep_read_chapters")) == 0 and opts and opts.from_reader then
        -- Never delete the file that is open in the reader; do it on close.
        local now_ids = {}
        for _, id in ipairs(ids) do
            id = tostring(id)
            if self.reading and self.reading.chapter_id == id and self.library[self.reading.key] == entry then
                self.pending_delete = self.pending_delete or {}
                self.pending_delete[#self.pending_delete + 1] = { key = self.reading.key, id = id }
            else now_ids[#now_ids + 1] = id end
        end
        if #now_ids > 0 then self:deleteDownloads(entry, now_ids, true) end
    end
    if opts and opts.from_reader then
        for _, id in ipairs(ids) do pcall(self.pruneReadBacklog, self, entry, id) end
    end
end

-- "Keep read chapters": once chapter K was finished in the reader, the
-- downloads of read chapters before the last N read ones (K included) are
-- deleted. Unread chapters, bookmarked chapters and the open file stay.
function App:pruneReadBacklog(entry, chapter_id)
    local keep = self:pref("keep_read_chapters")
    keep = tonumber(keep)
    if not keep or keep < 1 or not entry.downloads or not next(entry.downloads) then return 0 end
    keep = math.max(1, math.floor(keep)) -- the chapter just finished always stays
    chapter_id = tostring(chapter_id)
    local list = App.sortChapters(entry.chapters or {}, false)
    local index
    for i, c in ipairs(list) do
        if tostring(c.id) == chapter_id then index = i; break end
    end
    if not index then return 0 end
    local read = entry.read or {}
    local counted, cutoff = 0, nil
    for i = index, 1, -1 do
        if read[tostring(list[i].id)] then
            counted = counted + 1
            if counted == keep then cutoff = i; break end
        end
    end
    if not cutoff then return 0 end
    local open = self.reading and self.reading.path
    local ids = {}
    for i = 1, cutoff - 1 do
        local id = tostring(list[i].id)
        local record = entry.downloads[id]
        if type(record) == "table" and record.path and read[id]
            and not (entry.bookmarks and entry.bookmarks[id]) and record.path ~= open then
            ids[#ids + 1] = id
        end
    end
    if #ids == 0 then return 0 end
    local removed = self:deleteDownloads(entry, ids, true)
    if removed > 0 then
        logger.info("mangalibrary: kept the last", keep, "read chapters; deleted", removed, "older download(s)")
    end
    return removed
end

-- Send reading progress to the linked trackers. One update runs at a time:
-- two at once could finish in the wrong order (the tracker ends one chapter
-- behind) and each would renew the login from the same old copy, where the
-- loser of that race logs the reader out. Later requests wait; for one manga
-- only the highest chapter is kept.
function App:updateTrackers(entry, chapter_number)
    chapter_number = tonumber(chapter_number)
    if not chapter_number then return end
    local key = self:entryKey(entry)
    self.tracker_pending = self.tracker_pending or {}
    self.tracker_order = self.tracker_order or {}
    if not self.tracker_pending[key] then self.tracker_order[#self.tracker_order + 1] = key end
    self.tracker_pending[key] = math.max(self.tracker_pending[key] or 0, chapter_number)
    if not self.tracker_busy then self:_nextTrackerUpdate() end
end

function App:_nextTrackerUpdate()
    local ok, Trackers = pcall(dofile, HERE .. "trackers/init.lua")
    if not ok or type(Trackers) ~= "table" or not Trackers.onChapterRead then
        self.tracker_pending, self.tracker_order = nil, nil
        return
    end
    local buffer = require("string.buffer")
    while self.tracker_order and #self.tracker_order > 0 do
        local key = table.remove(self.tracker_order, 1)
        local chapter_number = self.tracker_pending[key]
        self.tracker_pending[key] = nil
        local entry = self.library[key]
        -- The login as it is now (an earlier update may have renewed it).
        local creds = self.settings:readSetting("trackers") or {}
        -- Nothing to send (rereading, old chapters, logged out): no job.
        local wanted = false
        for id, link in pairs(entry and type(entry.trackers) == "table" and entry.trackers or {}) do
            if type(link) == "table" and link.remote_id ~= nil and Trackers.isLoggedIn(id, creds[id])
                and math.floor(chapter_number) >= 1
                and not ((tonumber(link.progress) or -1) >= math.floor(chapter_number)) then
                wanted = true
            end
        end
        if wanted then
            local creds_before = {}
            for id, c in pairs(creds) do creds_before[id] = buffer.encode(c) end
            self.tracker_busy = true
            local function finish()
                self.tracker_busy = false
                self:_nextTrackerUpdate()
            end
            self:job(function(http)
                -- Runs in a child: return the updated links and (renewed) logins.
                local results = Trackers.onChapterRead(http, creds, entry, chapter_number)
                return { results = results, links = entry.trackers, creds = creds }
            end, function(r)
                -- Whatever happens below, the next update must get its turn.
                local applied, problem = pcall(function()
                local current = self.library[key]
                -- Only links that are still there: one removed meanwhile stays removed.
                if current and type(current.trackers) == "table" and type(r) == "table" and type(r.links) == "table" then
                    for id, link in pairs(r.links) do
                        if current.trackers[id] ~= nil then current.trackers[id] = link end
                    end
                end
                -- Only logins the job renewed, and only where nothing changed
                -- here meanwhile (a new login, a logout).
                if type(r) == "table" and type(r.creds) == "table" then
                    local stored = self.settings:readSetting("trackers") or {}
                    local changed = false
                    for id, c in pairs(r.creds) do
                        if creds_before[id] and stored[id] ~= nil and buffer.encode(stored[id]) == creds_before[id]
                            and buffer.encode(c) ~= creds_before[id] then
                            stored[id] = c
                            changed = true
                        end
                    end
                    if changed then
                        self.settings:saveSetting("trackers", stored)
                        self:saveSettings()
                    end
                end
                if current then self:save(current) end
                local errors = {}
                for id, res in pairs(type(r) == "table" and r.results or {}) do
                    if type(res) == "table" and res.error then errors[#errors + 1] = id .. ": " .. tostring(res.error) end
                end
                if #errors > 0 then logger.warn("mangalibrary tracker update", table.concat(errors, "; ")) end
                end)
                if not applied then logger.warn("mangalibrary tracker update: result not applied", problem) end
                finish()
            end, function(err)
                logger.warn("mangalibrary tracker update failed", err)
                finish()
            end)
            return
        end
    end
end

-- The download queue stopped because the storage is full. One message (not
-- one per chapter), with the way to the cleanup page; a chapter that was
-- waiting to be opened is given up.
function App:onStorageFull(free)
    local p = self.pending_open
    if p then
        self.pending_open = nil
        if p.dialog then pcall(p.dialog.dismiss, p.dialog) end
    end
    if self.storage_full_dialog then return end
    local Download = dofile(HERE .. "download.lua")
    local text = Download.fullMessage(free) .. "\n\nDownloads are paused. Chapters already downloaded are untouched; " ..
        "the stopped one goes on where it was once you free up space and resume the download queue."
    if self.reading then
        -- Not over the reader: say where the cleanup page is.
        return self:message(text .. "\n\nSettings → Downloads and storage → Clean up storage.")
    end
    logger.warn("mangalibrary: message:", (text:gsub("\n+", " / ")))
    self.recent_messages = self.recent_messages or {}
    table.insert(self.recent_messages, { time = os.time(), text = text:sub(1, 300) })
    if #self.recent_messages > 20 then table.remove(self.recent_messages, 1) end
    local dialog
    dialog = ConfirmBox:new{ text = text, ok_text = "Free up space", cancel_text = "Close",
        ok_callback = function()
            if self.storage_full_dialog == dialog then self.storage_full_dialog = nil end
            self:open("options", { kind = "cleanup" })
        end,
        cancel_callback = function()
            if self.storage_full_dialog == dialog then self.storage_full_dialog = nil end
        end }
    self.storage_full_dialog = dialog
    UIManager:show(dialog)
    self:notifyTop("queue")
end

-- Size on disk and number of a manga's downloaded chapters (files that are
-- gone are not counted). Reads each file's size: call it on demand, not
-- while drawing.
-- Several records can name one file (the same chapter under two ids, or
-- two library copies of a manga): each file counts once. `seen` (optional)
-- is shared by the calls for several manga.
local function path_key(path) return path:lower() end
App.pathKey = path_key
function App:downloadUsage(entry, seen)
    local bytes, count = 0, 0
    seen = seen or {}
    for _, record in pairs(entry.downloads or {}) do
        local path = type(record) == "table" and record.path
        if path and not seen[path_key(path)] then
            seen[path_key(path)] = true
            local size = lfs.attributes(path, "size")
            if size then bytes, count = bytes + size, count + 1 end
        end
    end
    return bytes, count
end

-- The downloads of a manga that are read (not bookmarked, not the open
-- chapter): { ids, bytes }.
function App:readDownloads(entry)
    local ids, bytes, seen = {}, 0, {}
    local read, marks = entry.read or {}, entry.bookmarks or {}
    local open = self.reading and self.reading.path
    for id, record in pairs(entry.downloads or {}) do
        id = tostring(id)
        if read[id] and not marks[id] and type(record) == "table" and record.path and record.path ~= open then
            local first = not seen[path_key(record.path)]
            seen[path_key(record.path)] = true
            local size = lfs.attributes(record.path, "size")
            if size then
                ids[#ids + 1] = id
                if first then bytes = bytes + size end
            end
        end
    end
    return ids, bytes
end

-- Every download of a manga, except the chapter open in the reader.
-- drop_queued: also its chapters waiting in the download queue (and their
-- saved pages), which would only bring files back.
function App:deleteAllDownloads(entry, drop_queued)
    local open = self.reading and self.reading.path
    local ids = {}
    for id, record in pairs(entry.downloads or {}) do
        if not (type(record) == "table" and record.path and record.path == open) then ids[#ids + 1] = id end
    end
    if drop_queued then pcall(self.dropQueued, self, entry) end
    return self:deleteDownloads(entry, ids, true)
end

function App:dropQueued(entry)
    local queue = self.queue
    if not queue then return 0 end
    local Download = dofile(HERE .. "download.lua")
    local root = self:downloadDir():gsub("/+$", "")
    local dropped = 0
    for i = #queue.items, 1, -1 do
        local item = queue.items[i]
        if item.status ~= "done" and item.source_id == entry.source and item.manga
            and tostring(item.manga.id) == tostring(entry.manga.id) then
            if item.status == "queued" or item.status == "downloading" then queue:cancel(item.id) end
            table.remove(queue.items, i)
            dropped = dropped + 1
            local ok, _, _, working = pcall(Download.paths, root, item.source_id, item.manga, item.chapter)
            if ok and working and lfs.attributes(working, "mode") == "directory" then
                for f in lfs.dir(working) do
                    if f ~= "." and f ~= ".." then os.remove(working .. "/" .. f) end
                end
                lfs.rmdir(working)
                lfs.rmdir((working:match("^(.*)/[^/]+$")))
            end
        end
    end
    if dropped > 0 then queue:_save() end
    return dropped
end

-- Remove manga from the library, asking whether their downloads go too.
-- on_done() runs after a choice that changed something.
function App:askRemoveFromLibrary(entries, on_done)
    local bytes, count, seen = 0, 0, {}
    for _, entry in ipairs(entries) do
        local b, n = self:downloadUsage(entry, seen)
        bytes, count = bytes + b, count + n
    end
    local Storage = dofile(HERE .. "storage.lua")
    local what = #entries == 1 and ("\"" .. tostring(entries[1].manga and entries[1].manga.title or "") .. "\"")
        or (#entries .. " manga")
    local function remove(delete)
        local deleted = 0
        for _, entry in ipairs(entries) do
            if delete then deleted = deleted + self:deleteAllDownloads(entry, true) end
            self:setFavorite(entry, false)
        end
        if delete and deleted > 0 then
            self:toast(deleted .. " downloaded chapter" .. (deleted == 1 and "" or "s") .. " deleted")
        end
        if on_done then on_done() end
    end
    if count == 0 then
        return self:confirm("Remove " .. what .. " from the library?", "Remove", function() remove(false) end)
    end
    return self:menu("Remove " .. what .. " from the library?\n" .. count .. " downloaded chapter" ..
        (count == 1 and "" or "s") .. ", " .. Storage.size(bytes) .. ".", {
        { text = "Remove and delete downloads", callback = function() remove(true) end },
        { text = "Remove, keep downloads", callback = function() remove(false) end },
        { text = "Cancel" },
    })
end

-- Returns how many files were removed (several records naming one file
-- count once). Every record that named a removed file goes, in this manga
-- and in the others (its other library copy), so none is left pointing at
-- nothing.
function App:deleteDownloads(entry, ids, quiet)
    local removed, gone = 0, {}
    for _, id in ipairs(ids) do
        id = tostring(id)
        local record = entry.downloads and entry.downloads[id]
        if type(record) == "table" and record.path then
            local k = path_key(record.path)
            if not gone[k] then
                gone[k] = true
                if App.removeChapterFile(record.path) then removed = removed + 1 end
            end
            entry.downloads[id] = nil
        end
    end
    if next(gone) then
        for _, other in pairs(self.library) do
            local changed = false
            for id, record in pairs(other.downloads or {}) do
                if type(record) == "table" and record.path and gone[path_key(record.path)] then
                    other.downloads[id] = nil
                    changed = true
                end
            end
            if changed and other ~= entry then self:save(other) end
        end
    end
    self:save(entry)
    if not quiet then self:toast(removed .. " download(s) deleted") end
    return removed
end

function App:recordHistory(entry, chapter_id, page)
    if self:pref("incognito") then return end
    entry.history = { chapter_id = tostring(chapter_id), time = now(), page = page }
    -- A finished chapter keeps no page: the reader reports its last page
    -- once more after it was marked read, and a chapter stored with that
    -- page would open at its end the next time.
    if page and not (entry.read and entry.read[tostring(chapter_id)]) then
        entry.last_page = entry.last_page or {}
        entry.last_page[tostring(chapter_id)] = page
    end
    self:save(entry)
end

-- Locate the library entry/chapter owning a downloaded file.
function App:findByPath(path)
    if type(path) ~= "string" then return nil end
    for key, entry in pairs(self.library) do
        for id, record in pairs(entry.downloads or {}) do
            if record.path == path then return key, entry, id, record end
        end
    end
end

function App:chapterById(entry, id)
    id = tostring(id)
    for _, chapter in ipairs(entry.chapters or {}) do
        if tostring(chapter.id) == id then return chapter end
    end
end

-- Next unread chapter in reading order (ascending), Mihon's "Resume".
-- Cached until the next save (library screens ask for every visible card on
-- every repaint).
function App:nextToRead(entry)
    self._next_cache = self._next_cache or setmetatable({}, { __mode = "k" })
    local c = self._next_cache[entry]
    local list_gen = self.store:gen(entry)
    if c and c.gen == (self.lib_gen or 0) and c.chapters == list_gen and c.history == entry.history then
        return c.chapter, c.resuming
    end
    local chapter, resuming = self:_nextToRead(entry)
    self._next_cache[entry] = { gen = self.lib_gen or 0, chapters = list_gen, history = entry.history,
        chapter = chapter, resuming = resuming }
    return chapter, resuming
end

function App:_nextToRead(entry)
    local chapters = self:visibleChapters(entry, App.sortChapters(entry.chapters or {}, false))
    if entry.history and entry.history.chapter_id then
        local id = entry.history.chapter_id
        if not (entry.read and entry.read[id]) and self:chapterById(entry, id) then
            return self:chapterById(entry, id), true
        end
    end
    for _, chapter in ipairs(chapters) do
        if not (entry.read and entry.read[tostring(chapter.id)]) then return chapter, false end
    end
end

function App:nextChapter(entry, chapter)
    local chapters = App.sortChapters(entry.chapters or {}, false)
    for i, row in ipairs(chapters) do
        if tostring(row.id) == tostring(chapter.id) then
            for j = i + 1, #chapters do
                if not self:scanlatorHidden(entry, chapters[j]) then return chapters[j] end
            end
            return nil
        end
    end
end

-- Mihon's per-manga scanlator filter (`excludedScanlators` in backups and
-- sync): chapters from excluded groups are hidden everywhere.
function App:excludedScanlators(entry)
    local list = entry.mihon and entry.mihon.excluded_scanlators
    if type(list) ~= "table" or #list == 0 then return nil end
    local set = {}
    for _, name in ipairs(list) do set[name] = true end
    return set
end

function App:scanlatorHidden(entry, chapter, set)
    set = set or self:excludedScanlators(entry)
    return set ~= nil and chapter.scanlator ~= nil and set[chapter.scanlator] == true
end

function App:visibleChapters(entry, list)
    local set = self:excludedScanlators(entry)
    if not set then return list end
    local out = {}
    for _, c in ipairs(list) do
        if not self:scanlatorHidden(entry, c, set) then out[#out + 1] = c end
    end
    return out
end

function App:setScanlatorShown(entry, name, shown)
    entry.mihon = entry.mihon or {}
    local list = {}
    for _, n in ipairs(entry.mihon.excluded_scanlators or {}) do
        if n ~= name then list[#list + 1] = n end
    end
    if not shown then list[#list + 1] = name end
    table.sort(list)
    entry.mihon.excluded_scanlators = #list > 0 and list or nil
    self:save(entry)
end

-- Background jobs -----------------------------------------------------------
-- fn(http) runs in a subprocess with a direct HTTP client.
function App:job(fn, on_done, on_error, opts)
    local http = self.http_direct
    return Async.run(function() return fn(http) end, on_done, on_error, opts)
end

-- The one place that decides what happens when the network is needed.
-- Call it only for something the reader asked for and that obviously needs
-- the internet (queue resume/retry, search, browse, open a chapter that is
-- not downloaded, install an extension, restore from a link...). Work that
-- runs by itself (auto update, tracker and auto sync, covers, preloads) must
-- check App:isOnline() and stay silent instead; reading a downloaded
-- chapter needs no network at all.
--
-- Online: `fn` runs at once. Offline: it returns at once after a toast
-- "Wi-Fi is off. Connecting…"; Wi-Fi is turned on in the background, the
-- reader goes on using the app, and "Wi-Fi connected" is toasted when `fn`
-- runs. Nothing modal is shown and nothing waits longer than
-- App.WIFI_TIMEOUT seconds: then "Could not connect to Wi-Fi" is toasted and
-- every state is dropped, so the reader can try again.
--  * opts.queue: queue-type work (starts the download queue); it runs even
--    when the screen that asked is gone.
--  * Other work belongs to the screen on top when it asked: when that screen
--    was closed meanwhile `fn` does not run and opts.declined runs instead
--    (to undo a "loading" state). opts.declined also runs when connecting
--    failed.
--  * A second call while connecting starts no second connection: it says
--    "Still connecting…" and the latest `fn` replaces the earlier one of its
--    kind.
App.WIFI_TIMEOUT = 60

local function call(fn, ...)
    if not fn then return end
    local ok, err = pcall(fn, ...)
    if not ok then logger.warn("mangalibrary: Wi-Fi action failed:", err) end
end

function App:needNetwork(fn, opts)
    opts = opts or {}
    if self:isOnline() then return fn() end
    local action = { fn = fn, declined = opts.declined, queue = opts.queue }
    if not opts.queue then action.screen = self:top() end
    local net = self.net
    if net then
        -- Already connecting: keep the latest work of each kind.
        local slot = opts.queue and "queue" or "ui"
        local old = net[slot]
        net[slot] = action
        if old and old.screen ~= action.screen then call(old.declined) end
        return self:toast("Still connecting…")
    end
    self.net_seq = (self.net_seq or 0) + 1
    net = { id = self.net_seq }
    net[opts.queue and "queue" or "ui"] = action
    self.net = net
    local function timed_out() self:netFail(net) end
    net.timer = timed_out
    UIManager:scheduleIn(App.WIFI_TIMEOUT, timed_out)
    local action_setting = G_reader_settings and G_reader_settings:readSetting("wifi_enable_action")
    local ok, toggle = pcall(function() return Device:hasWifiToggle() end)
    -- Platforms where KOReader does not run Wi-Fi itself (Android...), or
    -- "ignore": KOReader's own way.
    if not (ok and toggle) or action_setting == "ignore" or not NetworkMgr.enableWifi then
        self:toast("Wi-Fi is off. Connecting…")
        local rok, err = pcall(NetworkMgr.runWhenConnected, NetworkMgr, function() self:netDone(net) end)
        if not rok then logger.warn("mangalibrary: runWhenConnected:", err); self:netFail(net) end
        return
    end
    -- KOReader is already connecting (restore after wake-up): wait for it.
    if NetworkMgr.pending_connection or NetworkMgr.pending_connectivity_check then
        return self:toast("Connecting to Wi-Fi…")
    end
    self:toast("Wi-Fi is off. Connecting…")
    -- After this tap has been handled and the toast drawn.
    UIManager:nextTick(function()
        if self.net == net then self:connectWifi(net) end
    end)
end
-- The name most screens use.
function App:online(fn, opts) return self:needNetwork(fn, opts) end

--- Connected: say so, run the queue work and, if its screen is still there,
-- the screen's work.
function App:netDone(net)
    if self.net ~= net then return end
    self.net = nil
    if net.timer then UIManager:unschedule(net.timer) end
    self:toast("Wi-Fi connected")
    if net.queue then call(net.queue.fn) end
    local ui = net.ui
    if ui then
        if ui.screen and ui.screen.closed then call(ui.declined) else call(ui.fn) end
    end
end

--- Could not connect (or took too long): all state is dropped, the waiting
-- screens are told, the reader can try again.
function App:netFail(net)
    if self.net ~= net then return end
    self.net = nil
    if net.timer then UIManager:unschedule(net.timer) end
    local list = self.wifi_list
    self.wifi_list = nil
    if list and not list.closed then pcall(UIManager.close, UIManager, list) end
    self:toast("Could not connect to Wi-Fi")
    for _, action in ipairs({ net.queue or false, net.ui or false }) do
        if action then call(action.declined) end
    end
end

--- The network list was closed without a connection.
function App:netListClosed()
    self.wifi_list = nil
    if self.net then self:netFail(self.net) end
end

-- Known networks first, KomaHon's own network list after (wifi.lua). Only
-- with KOReader's wpa_supplicant backend (Kobo and the like); elsewhere
-- KOReader's own way. Runs in the background of the app: no modal message.
function App:connectWifi(net)
    local done = function() self:netDone(net) end
    local failed = function() self:netFail(net) end
    local Wifi = self.wifi or dofile(HERE .. "wifi.lua")
    local ours = NetworkMgr.wpa_supplicant ~= nil
    -- Choosing a network in the list takes as long as the reader needs; the
    -- list closes on a tap outside or back and that ends the attempt.
    local function listed()
        if net.timer then UIManager:unschedule(net.timer); net.timer = nil end
    end
    local ok, on = pcall(NetworkMgr.isWifiOn, NetworkMgr)
    if ok and on then
        -- On but without an address: look for a network now.
        if not ours then
            -- KOReader's own search, without its prompt; what it shows
            -- hides on a tap.
            local rok, err = self:wifiGuard(NetworkMgr.reconnectOrShowNetworkMenu, NetworkMgr, done, true)
            if not rok then logger.warn("mangalibrary: Wi-Fi:", err); failed() end
            return
        end
        local connected_cb = function() NetworkMgr:scheduleConnectivityCheck(done) end
        local rok, result = pcall(Wifi.reconnect, self, NetworkMgr, connected_cb, true)
        if not rok then logger.warn("mangalibrary: Wi-Fi:", result) end
        if not rok or result == false then return failed() end
        if result == nil then listed() end
        return
    end
    -- KOReader turns Wi-Fi on and then asks reconnectOrShowNetworkMenu to
    -- find a network: KomaHon's way for this one call.
    local own = rawget(NetworkMgr, "reconnectOrShowNetworkMenu")
    if ours then
        NetworkMgr.reconnectOrShowNetworkMenu = function(nm, cb, interactive)
            local result = Wifi.reconnect(self, nm, cb, interactive)
            if result == nil then listed() end
            return result
        end
    end
    local status_ok, status = self:wifiGuard(NetworkMgr.enableWifi, NetworkMgr, done, true)
    if ours then NetworkMgr.reconnectOrShowNetworkMenu = own end
    if not status_ok then logger.warn("mangalibrary: turning on Wi-Fi failed:", status) end
    if not status_ok or status == false then
        logger.warn("mangalibrary: Wi-Fi did not come up")
        failed()
    end
end

--- The search that was running without blocking ended (wifi.lua): false =
-- no network (Wi-Fi goes off again), nil = the network list is up.
function App:wifiResumed(net, result)
    if self.net ~= net or not net then return end
    if result == false then
        pcall(NetworkMgr._abortWifiConnection, NetworkMgr)
        return self:netFail(net)
    end
    if result == nil and net.timer then
        UIManager:unschedule(net.timer)
        net.timer = nil
    end
end

-- Longest a message of the Wi-Fi flow stays up.
App.WIFI_MESSAGE_TIMEOUT = 60

--- Runs `fn(...)` (a call into KOReader's NetworkMgr) and makes every
-- message it puts on screen dismissable by a tap or back and
-- self-closing within WIFI_MESSAGE_TIMEOUT seconds: "Turning on Wi-Fi…",
-- "Scanning…", prompts. Hiding one does not touch the connection. Returns
-- like pcall.
function App:wifiGuard(fn, ...)
    local real = UIManager.show
    local limit = App.WIFI_MESSAGE_TIMEOUT
    UIManager.show = function(um, widget, ...)
        if type(widget) == "table" and (widget.text ~= nil) and not widget.toast and not widget.name then
            widget.dismissable = true
            if widget.timeout == nil or widget.timeout > limit then widget.timeout = limit end
            -- Boxes without a timeout of their own.
            if widget.ok_text or widget.choice1_text or widget.cancel_text then
                widget.timeout = nil
                UIManager:scheduleIn(limit, function() pcall(UIManager.close, UIManager, widget) end)
            end
        end
        return real(um, widget, ...)
    end
    local res = table.pack(pcall(fn, ...))
    UIManager.show = real
    return table.unpack(res, 1, res.n)
end

-- Send logs -----------------------------------------------------------------------
-- Uploads the end of crash.log and device facts (secrets removed, see
-- logreport.lua) and shows the code the server returns. Wi-Fi only when asked.
function App:sendLogs()
    local LR = dofile(HERE .. "logreport.lua")
    local url = LR.url(self)
    if not url then
        return self:message("This build has no log server.\n\nWhoever made it can set log_url in " ..
            "buildconfig.local.lua (see buildconfig.lua in the plugin folder).")
    end
    self:confirm("Send logs to the developer?\n\n" ..
        "Sends the end of KOReader's crash.log (up to " .. math.floor(LR.MAX_LOG / 1024) .. " KB), the app and " ..
        "KOReader versions, the device model, free memory and storage, and recent download errors.\n\n" ..
        "Removed first: API keys, tokens, passwords, cookies, and what says who you are or what you read " ..
        "(manga titles, file names, web addresses, your server names, usernames, emails, IP addresses). " ..
        "Only the developer can read the log; " ..
        "it is deleted after " .. LR.KEEP_DAYS .. " days.", "Send", function()
        self:online(function()
            -- Shown at once and until the answer replaces it (the upload
            -- can take a while on a Kobo): a tap hides it, the upload goes on.
            local sending = InfoMessage:new{ text = "Sending logs…\n\nThe code appears here in a moment." }
            UIManager:show(sending)
            pcall(UIManager.forceRePaint, UIManager) -- before the fork, not after it
            local function done() UIManager:close(sending) end
            -- Collect, redact and upload in the child: the log never sits in
            -- the UI process's memory.
            self:job(function(http)
                return LR.upload(http, LR.collect(self), url)
            end, function(res)
                done()
                self.settings:saveSetting("last_log_code", { code = res.code, time = os.time() })
                self:saveSettings()
                self:message("Logs sent.\n\nCode: " .. res.code .. "\n\nSend this code to the developer " ..
                    "with a few words about what went wrong. It stays under Settings → Send logs.")
                local top = self:top()
                if top and not top.closed and top.refresh then top:refresh() end
            end, function(err)
                done()
                self:message("Could not send the logs.\n\n" .. tostring(err):sub(1, 300))
            end, { timeout = 240 })
        end)
    end)
end

--- True when this build (or a setting) names a log server.
function App:hasLogServer()
    return dofile(HERE .. "logreport.lua").url(self) ~= nil
end

--- "KH-7Q4M · 29 Nov" for the last upload, or nil.
function App:lastLogCode()
    local last = self.settings:readSetting("last_log_code")
    if type(last) ~= "table" or not last.code then return nil end
    return last.code .. (last.time and (" · sent " .. os.date("%d %b %H:%M", last.time)) or "")
end

-- SyncYomi ------------------------------------------------------------------------
function App:syncConfigured()
    local cfg = self.settings:readSetting("syncyomi")
    return cfg and cfg.url and cfg.api_key and cfg or nil
end

-- Mihon source -> our source. A Mihon extension is a "suwayomi:<id>"
-- source here (backup.lua maps what is left to it). The sources KomaHon once
-- had built in are only used for manga this library already holds under
-- them (the second return value says which), so a backup or a sync finds
-- those again instead of adding a second copy.
function App:mihonResolver()
    local Backup = dofile(HERE .. "backup.lua")
    local removed = self:removedSources()
    local sources = self.sources
    -- Manga a restore kept under their Mihon source ("mihon:<id>"), and the
    -- manga of removed sources.
    local kept, held = {}, {}
    for key, entry in pairs(self.library) do
        local id = type(entry.source) == "string" and entry.source:match("^mihon:(.+)$")
        if id then kept[id] = true end
        if removed.get(entry.source) or Backup.KNOWN_SOURCES[entry.source] then held[key] = true end
    end
    local function holds(source_id)
        return function(manga_id) return held[App.key(source_id, manga_id)] == true end
    end
    local by_name = {}
    for id, source in pairs(self.sources) do
        if not source.alias_of then by_name[(source.name or ""):lower():gsub("%s*%(.-%)", "")] = id end
    end
    -- Returns our source id; for a removed source also holds(manga_id) and
    -- the source to use for manga the library does not hold (may be nil).
    return function(mihon_id, name, lang)
        mihon_id = tostring(mihon_id)
        local now = sources["suwayomi:" .. mihon_id] and ("suwayomi:" .. mihon_id)
            or by_name[(name or ""):lower():gsub("%s*%(.-%)", "")]
        local old = Backup.defaultResolve(mihon_id, name, lang)
        if old and not sources[old] then
            if next(held) then return old, holds(old), now end
            old = nil
        end
        if now or old then return now or old end
        -- Sync merges into those entries instead of keeping a second copy.
        if kept[mihon_id] then return "mihon:" .. mihon_id end
        return nil
    end
end

-- Merge a synced library into the live one, in place: entry objects stay the
-- same (screens and the download queue hold them), files stay local, and
-- reading done while the sync ran is kept.
local SYNC_LOCAL_ONLY = { downloads = true, history = true, last_page = true, viewer = true, read = true,
    reader_fit = true, reader_rotate = true }
-- What a sync changed, worked out in the sync's background process.
-- syncSnapshot(library) before the sync, syncDiff(library, snapshot) after:
-- { changed = { key = entry }, removed = { keys }, same_chapters = { key = true },
--   fields = { key = { names of the fields the sync changed } } }.
-- An untouched table serialises to the same bytes; one the sync rebuilt with
-- equal content may not, which only costs a comparison in the UI process.
function App.syncSnapshot(library)
    local buffer = require("string.buffer")
    local snap = { entry = {}, chapters = {} }
    for key, entry in pairs(library) do
        local fields = {}
        for field, value in pairs(entry) do
            if field ~= "chapters" then fields[field] = buffer.encode(value) end
        end
        snap.entry[key] = fields
        snap.chapters[key] = entry.chapters and buffer.encode(entry.chapters) or ""
    end
    return snap
end
function App.syncDiff(library, snap)
    local buffer = require("string.buffer")
    local changed, removed, same_chapters, fields = {}, {}, {}, {}
    for key, entry in pairs(library) do
        local chapters = entry.chapters
        local chapters_same = snap.chapters[key] == (chapters and buffer.encode(chapters) or "")
        local before = snap.entry[key]
        local list = {}
        for field, value in pairs(entry) do
            if field ~= "chapters" and not (before and before[field] == buffer.encode(value)) then
                list[#list + 1] = field
            end
        end
        for field in pairs(before or {}) do
            if entry[field] == nil then list[#list + 1] = field end
        end
        if not chapters_same then list[#list + 1] = "chapters" end
        if #list > 0 or not before then
            changed[key] = entry
            if before then
                fields[key] = list
                if chapters_same then same_chapters[key] = true end
            end
        end
    end
    for key in pairs(snap.entry) do
        if library[key] == nil then removed[#removed + 1] = key end
    end
    return { changed = changed, removed = removed, same_chapters = same_chapters, fields = fields }
end

-- opts (a sync that reports only what it changed, see syncNow):
--   removed        keys the sync dropped (default: keys of `before` that
--                  are not in `synced`)
--   same_chapters  keys whose chapter list is unchanged: the list this
--                  process holds stays, so its file is not written again
--   fields         key -> names of the fields the sync changed. Only those
--                  are taken over: the sync worked on a copy of the library
--                  from when it started, and whatever else changed here
--                  meanwhile (tracker progress, a bookmark, a category, a
--                  refreshed chapter list) is newer than its copy.
-- Returns the keys it touched.
function App:applySynced(before, synced, opts)
    opts = opts or {}
    local touched = {}
    local removed = opts.removed
    if not removed then
        removed = {}
        for key in pairs(before) do
            if synced[key] == nil then removed[#removed + 1] = key end
        end
    end
    for _, key in ipairs(removed) do
        local entry = self.library[key]
        if entry and synced[key] == nil then
            if entry.downloads and next(entry.downloads) then
                entry.favorite = false -- removed elsewhere; keep the files
            else
                self.library[key] = nil
            end
        end
        -- (An in-process sync has removed it from the shared table already.)
        if synced[key] == nil then touched[#touched + 1] = key end
    end
    local same_chapters = opts.same_chapters or {}
    for key, incoming in pairs(synced) do
        touched[#touched + 1] = key
        local entry = self.library[key]
        if not entry then
            self.library[key] = incoming
        else
            -- nil: the sync did not say which fields it changed (all of them).
            local by_sync
            if opts.fields and opts.fields[key] then
                by_sync = {}
                for _, field in ipairs(opts.fields[key]) do by_sync[field] = true end
            end
            for field, value in pairs(incoming) do
                if not SYNC_LOCAL_ONLY[field] and not (field == "chapters" and same_chapters[key] and entry.chapters)
                    and (not by_sync or by_sync[field]) then
                    entry[field] = value
                end
            end
            for field in pairs(entry) do
                if incoming[field] == nil and not SYNC_LOCAL_ONLY[field] and field ~= "chapters" and field ~= "fetched"
                    and (not by_sync or by_sync[field]) then
                    entry[field] = nil
                end
            end
            -- Read state: the synced one, plus chapters read here meanwhile.
            -- (Untouched by the sync: what is here is the newest.)
            if not by_sync or by_sync.read then
                local read_before = before[key] or {}
                local read = {}
                for id, v in pairs(incoming.read or {}) do if v then read[id] = true end end
                for id, v in pairs(entry.read or {}) do
                    if v and not read_before[id] then read[id] = true end
                end
                entry.read = read
            end
            -- Page within a chapter: the furthest one wins, unless finished.
            if incoming.last_page then
                entry.last_page = entry.last_page or {}
                for id, page in pairs(incoming.last_page) do
                    local mine = tonumber(entry.last_page[id]) or 0
                    if (tonumber(page) or 0) > mine then entry.last_page[id] = page end
                end
            end
            if incoming.history and (not entry.history or (incoming.history.time or 0) > (entry.history.time or 0)) then
                entry.history = incoming.history
            end
        end
    end
    return touched
end

-- cb(err, stats). opts.silent: no Wi-Fi prompt, no dialogs.
function App:syncNow(cb, opts)
    opts = opts or {}
    local cfg = self:syncConfigured()
    if not cfg then return cb and cb("Set the SyncYomi server URL and API key first (More → Data and storage).") end
    if self.syncing then return cb and cb("A sync is already running") end
    local function run()
        self.syncing = true
        self:flush()
        local library, categories = self.library, self.categories
        local categories_before = {}
        for i, c in ipairs(categories) do categories_before[i] = c end
        local before = {}
        for k, e in pairs(self.library) do
            local read = {}
            for id, v in pairs(e.read or {}) do if v then read[id] = true end end
            before[k] = read
        end
        local resolve = self:mihonResolver()
        local state = self.settings:readSetting("sync_state") or {}
        local foreign = DataStorage:getSettingsDir() .. "/mangalibrary-sync-foreign.lua"
        local suwayomi = self:suwayomiConfig() ~= nil
        -- The child reports its current step through this file.
        local progress = DataStorage:getSettingsDir() .. "/mangalibrary-sync-progress.txt"
        os.remove(progress)
        self.sync_status, self.sync_started = "Starting", os.time()
        local function poll_progress()
            if not self.syncing then return end
            local f = io.open(progress, "r")
            local text = f and f:read("*l")
            if f then f:close() end
            if text and text ~= "" and text ~= self.sync_status then
                self.sync_status = text
                self:notifyTop("sync_progress")
            end
            UIManager:scheduleIn(1, poll_progress)
        end
        UIManager:scheduleIn(1, poll_progress)
        self.sync_job = self:job(function(http)
            local Sync = dofile(HERE .. "sync.lua")
            Sync.progress_path = progress
            local client = Sync.new(http, { url = cfg.url, api_key = cfg.api_key,
                allow_http = cfg.url:match("^http://") ~= nil, state = state,
                resolve_source = resolve, suwayomi_fallback = suwayomi, foreign_path = foreign })
            -- Most syncs change a few manga or none. Sending the whole
            -- library back made the UI process decode it, replace every
            -- chapter list and write every file again (many seconds without
            -- a response on a Kobo): find out here, in the background, what
            -- the sync changed and send back only that.
            self:warmLibrary()
            local snap = App.syncSnapshot(library)
            local _, _, stats = client:syncNow(library, categories)
            local result = App.syncDiff(library, snap)
            result.categories, result.state, result.stats = categories, client.state, stats
            return result
        end, function(result)
            self.syncing, self.sync_job = false, nil
            self.sync_status = nil
            os.remove(progress)
            result = result or {}
            local touched = {}
            if type(result.changed) == "table" then
                touched = self:applySynced(before, result.changed,
                    { removed = result.removed or {}, same_chapters = result.same_chapters,
                      fields = result.fields })
            end
            local categories_changed = false
            if type(result.categories) == "table" then
                -- Copy first: in-process jobs hand back this very table.
                local incoming = {}
                for i, c in ipairs(result.categories) do incoming[i] = c end
                categories_changed = #incoming ~= #categories_before
                for i, c in ipairs(incoming) do
                    if c ~= categories_before[i] then categories_changed = true end
                end
                for i = #self.categories, 1, -1 do self.categories[i] = nil end
                for i, c in ipairs(incoming) do self.categories[i] = c end
            end
            self.settings:saveSetting("sync_state", result.state)
            self.settings:saveSetting("last_sync", os.time())
            self.last_sync_attempt = os.time()
            -- Only the manga the sync touched are written.
            self.lib_gen = (self.lib_gen or 0) + 1
            self.dirty_keys = self.dirty_keys or {}
            for _, key in ipairs(touched) do self.dirty_keys[key] = true end
            self:saveSettings()
            -- "sync_idle": nothing changed, so screens that show the library
            -- do not redraw (a settings page still updates its "last sync").
            self:coolLibrary()
            self:notifyTop((#touched > 0 or categories_changed) and "sync" or "sync_idle")
            if cb then cb(nil, result.stats or {}) end
        end, function(err)
            self.syncing, self.sync_job = false, nil
            self.sync_status = nil
            os.remove(progress)
            self.last_sync_attempt = os.time()
            self:coolLibrary()
            logger.warn("mangalibrary: sync failed", err)
            if cb then cb(tostring(err)) end
        end, { timeout = 300 })
    end
    if opts.silent then
        if self:isOnline() then return run() end
        return cb and cb("offline")
    end
    self:online(run, { declined = function() if cb then cb("Wi-Fi is off.") end end })
end

-- Background sync: when the app opens, a few minutes after reading, when
-- Wi-Fi comes up and on wake. Never while a chapter is open, never asks for
-- Wi-Fi. Reading several chapters in a row syncs once: each chapter closed
-- restarts the wait, and one run covers all of them.
App.SYNC_READ_DELAY = 20   -- seconds of quiet after the last chapter
App.SYNC_GAP = 600          -- minimum between background syncs (open and pending reads excepted: 120)
function App:autoSync(reason)
    if not self:syncConfigured() or self:pref("sync_auto") == false then return end
    if reason == "read" then
        self.sync_read_pending = true
        if self.sync_read_timer then UIManager:unschedule(self.sync_read_timer) end
        self.sync_read_timer = function()
            self.sync_read_timer = nil
            self:autoSync("pending")
        end
        UIManager:scheduleIn(App.SYNC_READ_DELAY, self.sync_read_timer)
        return
    end
    if self.reading or self.syncing then return end
    local gap = (reason == "open" or self.sync_read_pending) and 120 or App.SYNC_GAP
    if self.last_sync_attempt and os.time() - self.last_sync_attempt < gap then return end
    self.last_sync_attempt = os.time()
    if self.sync_read_timer then UIManager:unschedule(self.sync_read_timer); self.sync_read_timer = nil end
    self.sync_read_pending = false
    -- Offline use is normal: silent, no Wi-Fi prompt, runs in the background.
    self:syncNow(function(err, stats)
        -- Background sync stays quiet when it works. A failure is shown,
        -- but never on top of a page being read.
        if err and err ~= "offline" and not self.reading then
            self:toast("Sync failed: " .. tostring(err):sub(1, 80))
        end
        if err then self.sync_read_pending = true end
    end, { silent = true })
end

-- Fetch details + chapters, merge into entry. cb(err)
-- A manga synced from another device whose Mihon extension the Suwayomi
-- server does not run yet: install it there on demand (the server keeps
-- only the extensions somebody actually reads). cb(err)
function App:installSuwayomiSource(entry, cb)
    local sid = type(entry.source) == "string" and entry.source:match("^suwayomi:(%-?%d+)$")
    local cfg = self:suwayomiConfig()
    if not (sid and cfg and cfg.url) then return cb(self:goneMessage(entry.source, entry)) end
    local info = self:goneSourceInfo(entry.source, entry)
    local name, lang = info.name, info.lang
    self:toast("Installing " .. tostring(name or "the extension") .. " on the Suwayomi server…")
    return self:job(function(http)
        local Suwayomi = dofile(HERE .. "suwayomi.lua")
        local client = Suwayomi.new(http, cfg)
        local sources, installed = client:installForSource(sid, name, lang, http)
        return { sources = sources, installed = installed and installed.name,
            extensions = installed and client:extensions({ cached = true }, http) or nil }
    end, function(result)
        self.settings:saveSetting("suwayomi_sources", result.sources)
        if result.extensions and self.extensions then self.extensions:storeSuwayomiExtensions(result.extensions) end
        self:loadSources()
        if self.extensions then self.extensions:invalidate() end
        if not self.sources[entry.source] then
            return cb(self:goneMessage(entry.source, entry))
        end
        if result.installed then self:toast("Installed " .. result.installed .. " on the Suwayomi server") end
        cb(nil)
    end, function(err) cb(err) end, { timeout = 300 })
end

function App:refreshManga(entry, cb, opts)
    local source = self.sources[entry.source]
    if not source and type(entry.source) == "string" and entry.source:match("^suwayomi:")
        and not (opts and opts.no_install) then
        return self:installSuwayomiSource(entry, function(err)
            if err then return cb and cb(err) end
            local o = {}
            for k, v in pairs(opts or {}) do o[k] = v end
            o.no_install = true
            self:refreshManga(entry, cb, o)
        end)
    end
    if not source and self:sourceGone(entry.source) then return cb and cb(self:goneMessage(entry.source)) end
    if not source then return cb and cb(self:goneMessage(entry.source, entry)) end
    local manga = {}
    for k, v in pairs(entry.manga) do manga[k] = v end
    local key = self:entryKey(entry)
    return self:job(function(http)
        local details
        if source.details and not (opts and opts.chapters_only) then
            local ok, value = pcall(source.details, source, http, manga)
            if ok then details = value else details = { _error = tostring(value) } end
        end
        local chapters = source:chapters(http, manga)
        return { details = details, chapters = chapters }
    end, function(result)
        local current = self.library[key] or entry
        local _, problem = self:mergeFetched(current, result.details, result.chapters)
        if cb then cb(problem, current) end
    end, function(err)
        if cb then cb(err) end
    end, { timeout = 180 })
end

-- Read marks, bookmarks and page positions stored under chapter ids the
-- source no longer lists (an extension changed its URL scheme, or the
-- manga was synced from a device running an older extension): carry them
-- to the fetched chapters with the same number, as Mihon's migration does.
-- The old keys stay, so nothing is lost if the old ids come back.
function App.carryByNumber(entry, old_chapters, chapters)
    local current, by_number = {}, {}
    for _, c in ipairs(chapters) do
        local id = tostring(c.id)
        current[id] = true
        local n = tonumber(c.number)
        if n then
            by_number[n] = by_number[n] or {}
            table.insert(by_number[n], id)
        end
    end
    local old_number = {}
    for _, c in ipairs(old_chapters or {}) do
        local id = tostring(c.id)
        if not current[id] and tonumber(c.number) then old_number[id] = tonumber(c.number) end
    end
    if not next(old_number) then return 0 end
    local carried = 0
    for _, field in ipairs({ "read", "bookmarks", "last_page" }) do
        local map = entry[field]
        if type(map) == "table" then
            local add = {}
            for id, value in pairs(map) do
                local n = value and old_number[tostring(id)]
                for _, new_id in ipairs(n and by_number[n] or {}) do
                    if map[new_id] == nil and add[new_id] == nil then add[new_id] = value end
                end
            end
            for id, value in pairs(add) do map[id] = value; carried = carried + 1 end
        end
    end
    return carried
end

function App:mergeFetched(entry, details, chapters)
    local source = self.sources[entry.source]
    if entry.favorite and source and source.name and not source.alias_of then entry.source_name = source.name end
    if type(details) == "table" and not details._error then
        for _, k in ipairs({ "title", "author", "artist", "description", "genres", "status", "cover_url", "url", "suwayomi_id", "nsfw", "update_strategy" }) do
            if details[k] ~= nil and details[k] ~= "" then entry.manga[k] = details[k] end
        end
        entry.details_update = now()
    end
    local new = {}
    -- A source that suddenly lists nothing (a block page, a changed site)
    -- is an error, as in Mihon: the chapters already known stay.
    if type(chapters) == "table" and #chapters == 0 and entry.chapters and #entry.chapters > 0 then
        self:save(entry)
        return new, "The source listed no chapters. The saved chapter list was kept."
    end
    if type(chapters) == "table" then
        local first_fetch = entry.chapters == nil or entry.fetched == nil or next(entry.fetched) == nil
        entry.fetched = entry.fetched or {}
        local t = now()
        -- A chapter whose number was already listed under another id (the
        -- source changed its URLs) is not news.
        local known_number = {}
        for _, c in ipairs(entry.chapters or {}) do
            if tonumber(c.number) then known_number[tonumber(c.number)] = true end
        end
        for _, chapter in ipairs(chapters) do
            local id = tostring(chapter.id)
            if entry.fetched[id] == nil then
                local renamed = tonumber(chapter.number) and known_number[tonumber(chapter.number)]
                entry.fetched[id] = (first_fetch or not entry.favorite or renamed) and 0 or t
                if renamed then goto continue end
                if not first_fetch and entry.favorite then new[#new + 1] = chapter end
            end
            ::continue::
        end
        App.carryByNumber(entry, entry.chapters, chapters)
        entry.chapters = chapters
        entry.last_update = t
    end
    self:save(entry)
    return new
end

-- Library update (Mihon's pull-to-refresh / "Update library").
App.DETAILS_EVERY = 86400

-- A manga its extension marks as never getting new chapters (Mihon's
-- UpdateStrategy.ONLY_FETCH_ONCE, used by gallery sources: one chapter,
-- complete when it appears). From the Suwayomi server's details or from a
-- Mihon backup.
function App.fetchOnce(entry)
    local manga, mihon = entry.manga or {}, entry.mihon
    if manga.update_strategy then return manga.update_strategy == "fetch_once" end
    return mihon ~= nil and tonumber(mihon.update_strategy) == 1
end

-- Library updates cover the manga with "Keep updated" on (entry.keep_updated;
-- off for new manga and for restored backups). The reader can leave whole
-- sources out (setting "update_skip_sources", source id -> true). A manga its
-- extension marks "fetch once" is left out once it has its chapters.
function App:keepsUpdated(entry) return entry.keep_updated == true end
function App:setKeepUpdated(entry, value)
    entry.keep_updated = value and true or nil
    self:save(entry)
end
-- How many library manga are kept updated (in `category` when given).
function App:keptUpdatedCount(category)
    local n = 0
    for _, entry in ipairs(self:favorites(category)) do
        if entry.keep_updated then n = n + 1 end
    end
    return n
end
-- Returns whether the source is left out.
function App:skipsSourceInUpdates(source_id)
    return (self.settings:readSetting("update_skip_sources") or {})[source_id] == true
end
function App:setSkipSourceInUpdates(source_id, skip)
    local choices = self.settings:readSetting("update_skip_sources") or {}
    choices[source_id] = skip and true or nil
    self.settings:saveSetting("update_skip_sources", choices)
end

-- Why a manga kept updated is left out of an update, or nil: "source" (the
-- reader left its source out), "gallery" (marked "fetch once" and its
-- chapters are known), "completed", "unread", "missing" (source not
-- available). `choices` is the "update_skip_sources" setting.
App.UPDATE_SKIP_ORDER = { "source", "gallery", "completed", "unread", "missing" }
local SKIP_TEXT = {
    source = { "from a source left out", "from sources left out" },
    gallery = { "complete gallery", "complete galleries" },
    completed = { "completed", "completed" },
    unread = { "with unread chapters", "with unread chapters" },
    missing = { "source not available", "source not available" },
}
function App:updateSkipReason(entry, choices)
    if not self.sources[entry.source] then return "missing" end
    if choices[entry.source] == true then return "source" end
    if App.fetchOnce(entry) and entry.chapters and #entry.chapters > 0 then return "gallery" end
    if self:pref("update_only_ongoing") and entry.manga.status == "completed" then return "completed" end
    if self:pref("update_skip_unread") and self:unreadCount(entry) > 0 then return "unread" end
end
-- "Skipped 120: 100 complete galleries, 20 from sources left out", or nil.
function App.updateSkipText(skipped)
    local total, parts = 0, {}
    for _, reason in ipairs(App.UPDATE_SKIP_ORDER) do
        local n = skipped[reason] or 0
        if n > 0 then
            total = total + n
            parts[#parts + 1] = n .. " " .. SKIP_TEXT[reason][n == 1 and 1 or 2]
        end
    end
    if total == 0 then return nil end
    return "Skipped " .. total .. ": " .. table.concat(parts, ", ")
end

-- Updates the manga kept updated. opts.auto: the automatic run (quiet when
-- there is nothing to do).
function App:updateLibrary(category, on_progress, opts)
    if self.update_job then return self:toast("Library update already running") end
    local entries, skipped = {}, {}
    local choices = self.settings:readSetting("update_skip_sources") or {}
    for _, entry in ipairs(self:favorites(category)) do
        if entry.keep_updated then
            local reason = self:updateSkipReason(entry, choices)
            if reason then skipped[reason] = (skipped[reason] or 0) + 1 else entries[#entries + 1] = entry end
        end
    end
    self.last_update_skipped = skipped
    local skip_text = App.updateSkipText(skipped)
    if #entries == 0 then
        if opts and opts.auto then return end
        if self:keptUpdatedCount(category) == 0 then
            return self:toast("No manga kept updated.\nTurn on Keep updated on a manga page.")
        end
        return self:toast("Nothing to update" .. (skip_text and ("\n" .. skip_text) or ""))
    end
    if opts and opts.auto then self:setPref("last_library_update", now()) end
    local index, new_total, failures = 0, 0, {}
    local auto = self:pref("auto_download_new")
    local function step()
        index = index + 1
        if index > #entries then
            self.update_job, self.update_status = nil, nil
            self:setPref("last_library_update", now())
            self:toast((new_total > 0 and (new_total .. " new chapter(s)") or "No new chapters")
                .. (#failures > 0 and (" · " .. #failures .. " failed") or "")
                .. (skip_text and ("\n" .. skip_text) or ""))
            self.last_update_failures = failures
            self:notifyTop()
            return
        end
        local entry = entries[index]
        self.update_status = string.format("Updating %d of %d: %s", index, #entries, entry.manga.title or "")
        self:notifyTop()
        if on_progress then on_progress(index, #entries) end
        local key = self:entryKey(entry)
        local before = {}
        for id in pairs(entry.fetched or {}) do before[id] = true end
        self.update_job = self:refreshManga(entry, function(err, current)
            if err then
                failures[#failures + 1] = (entry.manga.title or "?") .. ": " .. tostring(err)
            else
                local fresh = {}
                for _, chapter in ipairs(current.chapters or {}) do
                    if not before[tostring(chapter.id)] and ((current.fetched or {})[tostring(chapter.id)] or 0) > 0 then
                        fresh[#fresh + 1] = chapter
                    end
                end
                new_total = new_total + #fresh
                if auto and #fresh > 0 then
                    local limit = self:pref("auto_download_limit")
                    local list = App.newToDownload(current, fresh)
                    for i = 1, math.min(#list, limit) do
                        self:enqueue(self.sources[current.source], current.manga, list[i])
                    end
                end
            end
            UIManager:nextTick(step)
        -- The chapter list every time; title, status, cover and the rest only
        -- when they were last fetched over a day ago. Each is a request to
        -- the manga's site, and details rarely change.
        end, { chapters_only = now() - (entry.details_update or 0) < App.DETAILS_EVERY })
        if self.update_job then self.update_job.key = key end
    end
    self:online(step)
end
-- The automatic check: when the app opens, at most once a day, on Wi-Fi that
-- is already on (never asks to turn it on).
App.UPDATE_EVERY = 24 * 3600
function App:autoUpdateLibrary()
    if not self:pref("update_on_open") or self.update_job then return end
    if now() - (self:pref("last_library_update") or 0) < App.UPDATE_EVERY then return end
    if not self:isOnline() then return end
    self:updateLibrary(nil, nil, { auto = true })
end
function App:cancelUpdate()
    if self.update_job and self.update_job.cancel then self.update_job:cancel() end
    self.update_job, self.update_status = nil, nil
    self:notifyTop()
end

-- Updates feed: chapters that appeared after the manga was in the library.
-- Unread chapters in the Updates feed (bottom-nav badge), cached until the
-- next save.
function App:updatesBadge()
    local gen = self.lib_gen or 0
    if self._updates_badge and self._updates_badge.gen == gen then return self._updates_badge.n end
    local n = 0
    for _, row in ipairs(self:updatesFeed(99)) do
        if not (row.entry.read and row.entry.read[tostring(row.chapter.id)]) then n = n + 1 end
    end
    self._updates_badge = { gen = gen, n = n }
    return n
end

function App:updatesFeed(limit)
    local rows = {}
    for key, entry in pairs(self.library) do
        if entry.favorite and entry.fetched then
            for _, chapter in ipairs(entry.chapters or {}) do
                local t = entry.fetched[tostring(chapter.id)]
                if t and t > 0 then
                    rows[#rows + 1] = { key = key, entry = entry, chapter = chapter, time = t }
                end
            end
        end
    end
    table.sort(rows, function(a, b)
        if a.time ~= b.time then return a.time > b.time end
        return (tonumber(a.chapter.number) or 0) > (tonumber(b.chapter.number) or 0)
    end)
    while limit and #rows > limit do rows[#rows] = nil end
    return rows
end

function App:historyFeed()
    local rows = {}
    local row_mt = { __index = function(row, field)
        if field ~= "chapter" then return nil end
        local chapter = self:chapterById(row.entry, row.entry.history and row.entry.history.chapter_id) or false
        rawset(row, "chapter", chapter)
        return chapter
    end }
    for key, entry in pairs(self.library) do
        if entry.history and entry.history.time then
            -- row.chapter is looked up when a row is shown (the chapter
            -- list is in a file).
            rows[#rows + 1] = setmetatable({ key = key, entry = entry, time = entry.history.time }, row_mt)
        end
    end
    table.sort(rows, function(a, b) return a.time > b.time end)
    return rows
end

-- Downloads -------------------------------------------------------------------
-- opts.quiet: no toast (a chapter's own download icon shows the progress).
function App:downloadChapters(entry, chapters, opts)
    local quiet = opts and opts.quiet
    local source = self.sources[entry.source]
    if not source then return self:goneNotice(entry) end
    local added, kept = 0, 0
    for _, chapter in ipairs(App.sortChapters(chapters, false)) do
        if self:keepDownload(entry, chapter.id) then
            kept = kept + 1
        elseif not self:isDownloaded(entry, chapter.id) then
            local _, is_new = self:enqueue(source, entry.manga, chapter)
            if is_new then added = added + 1 end
        end
    end
    if kept > 0 and added == 0 and not quiet then
        self:toast(kept == 1 and "Chapter kept for offline reading" or (kept .. " chapters kept for offline reading"))
    end
    if added > 0 then
        if not quiet then self:toast(added .. " chapter(s) queued") end
        self:wantNetworkForQueue()
    end
    return added + kept
end

function App:jobFor(entry, chapter_id)
    local key = App.key(entry.source, entry.manga.id) .. ":" .. tostring(chapter_id)
    for _, job in ipairs(self.queue:list()) do
        if job.chapter and job.source_id == entry.source
            and tostring(job.manga.id) == tostring(entry.manga.id)
            and tostring(job.chapter.id) == tostring(chapter_id) then
            return job
        end
    end
    return nil, key
end

function App:onQueueChange(items)
    -- Open a chapter that the user tapped while it was downloading.
    if self.pending_open then
        local p = self.pending_open
        local entry = self.library[p.key]
        local job = entry and self:jobFor(entry, p.chapter_id)
        if entry and self:isDownloaded(entry, p.chapter_id) then
            self.pending_open = nil
            if p.dialog then p.dialog:update("Opening…", 1); p.dialog:dismiss() end
            local chapter = self:chapterById(entry, p.chapter_id) or { id = p.chapter_id }
            UIManager:nextTick(function() self:openChapter(entry, chapter) end)
        elseif job and Stream.ready(job) and not p.stream_failed
            and Stream.canOpen(self, entry, self:chapterById(entry, p.chapter_id) or { id = p.chapter_id }, job, p.start_page) then
            -- Enough pages to start reading; the rest arrive while reading.
            self.pending_open = nil
            if p.dialog then p.dialog:update("Opening…", 1); p.dialog:dismiss() end
            local chapter = self:chapterById(entry, p.chapter_id) or { id = p.chapter_id }
            UIManager:nextTick(function()
                if not Stream.open(self, entry, chapter, job) then
                    -- Could not build the preview: open when the download is done.
                    p.stream_failed = true
                    self.pending_open = p
                    p.dialog = nil
                end
            end)
        elseif job and job.status == "failed" then
            self.pending_open = nil
            if p.dialog then p.dialog:dismiss() end
            self:message("Download failed: " .. tostring(job.error or job.message))
        elseif job and p.dialog then
            local total, done = tonumber(job.total) or 0, tonumber(job.done) or 0
            if total > 0 and done >= total then
                p.dialog:update("Packing " .. total .. " pages…", 1)
            elseif total > 0 then
                p.dialog:update(string.format("Page %d of %d", done, total), done / total)
            elseif job.status == "queued" then
                p.dialog:update(job.message or "Waiting for other downloads", 0)
            end
        end
    end
    -- Reading a chapter that is still downloading.
    local reading = self.reading
    if reading and reading.stream then
        for _, job in ipairs(items or {}) do
            if job.id == reading.stream.job_id then
                local ReaderUI = require("apps/reader/readerui")
                if ReaderUI.instance then
                    local ok, err = pcall(reading.stream.onJob, reading.stream, ReaderUI.instance, job)
                    if not ok then logger.warn("mangalibrary stream:", err) end
                end
                break
            end
        end
    end
    if not self.queue_notify_scheduled then
        self.queue_notify_scheduled = true
        UIManager:scheduleIn(1.5, function()
            self.queue_notify_scheduled = false
            self:notifyTop(self:queueStatusChanged() and "queue_status" or "queue")
        end)
    end
    Memory.wakePeriodic()
end

-- The library shows App:queueStatus() and ignores "queue" (per page)
-- notices. It is told ("queue_status") when the line starts, stops or says
-- something else, and when only the number changed at most once a minute.
App.STATUS_EVERY = 60
function App:queueStatusChanged()
    local text = self:queueStatus()
    local last = self.shown_queue_status
    if text == last then return false end
    local kind = function(t) return t and t:gsub("%d+", "#") end
    if kind(text) == kind(last) and os.time() - (self.shown_queue_status_at or 0) < App.STATUS_EVERY then
        return false
    end
    self.shown_queue_status, self.shown_queue_status_at = text, os.time()
    return true
end

function App:notifyTop(reason)
    self.ui_gen = (self.ui_gen or 0) + 1
    local top = self:top()
    if top and not top.closed and top.onAppChanged then top:onAppChanged(reason) end
end

-- Reading -------------------------------------------------------------------------
function App:flushPendingDeletes()
    local list = self.pending_delete
    self.pending_delete = nil
    for _, p in ipairs(list or {}) do
        local entry = self.library[p.key]
        if entry and not (self.reading and self.reading.chapter_id == p.id) then
            self:deleteDownloads(entry, { p.id }, true)
        end
    end
end

-- Preloading: while a chapter is read, the next ones are downloaded in the
-- background (the download queue's worker), so turning past the last page
-- opens the next chapter at once. How many depends on their length:
--   next chapter under 10 pages   the next 3
--   under 20 pages                the next 2
--   up to 80 pages                the next 1
--   more (whole volumes)          none: the reader waits for it or downloads it
-- The length is the chapter's page count where the server gives one,
-- otherwise that of the chapter being read.
function App.preloadCount(pages)
    pages = tonumber(pages)
    if not pages or pages <= 0 then return 0 end
    if pages < 10 then return 3 end
    if pages < 20 then return 2 end
    if pages <= App.PRELOAD_MAX_PAGES then return 1 end
    return 0
end
App.PRELOAD_MAX_PAGES = 80
App.PRELOAD_MIN_FREE = 300 * 1024 * 1024 -- storage left below which nothing is preloaded

function App:chapterPages(entry, chapter)
    local n = tonumber(chapter.page_count)
    if n and n > 0 then return n end
    local record = entry.downloads and entry.downloads[tostring(chapter.id)]
    n = type(record) == "table" and tonumber(record.pages)
    return n and n > 0 and n or nil
end

-- current_pages: pages of the open chapter (from the reader).
-- A preloaded chapter is a download like any other, in the folder chosen
-- for downloads. It is removed a day after it was read, or after a week
-- unread (pruneTemporary), unless the reader downloads or keeps it. Never
-- asks for Wi-Fi, and waits while memory or storage is short.
-- Runs when a chapter opens (Reading.onReaderReady), not near its end.
-- Every run says in the log (INFO) what it queued or why it queued nothing.
-- Returns the number of chapters queued, and that reason.
function App:preloadNext(entry, chapter, current_pages)
    local after = tostring(chapter.title or chapter.id)
    local function skip(why)
        logger.info("mangalibrary: preload after", after .. ": nothing queued,", why)
        return 0, why
    end
    local ahead = self:pref("download_ahead")
    if ahead == 0 or ahead == false then return skip("switched off in the settings") end
    local source = self.sources[entry.source]
    -- A manga whose source is gone (or not on the server): nothing can
    -- download it, and nothing is said on screen.
    if not source then return skip("source not available (" .. tostring(entry.source) .. ")") end
    if not self:isOnline() then return skip("offline (preloading never asks for Wi-Fi)") end
    if self.queue:isPaused() then return skip("downloads are paused") end
    local list = self:visibleChapters(entry, App.sortChapters(entry.chapters or {}, false))
    local index
    for i, c in ipairs(list) do
        if tostring(c.id) == tostring(chapter.id) then index = i; break end
    end
    if not index then return skip("the open chapter is not in the chapter list") end
    local following = list[index + 1]
    if not following then return skip("this is the last chapter") end
    local pages = self:chapterPages(entry, following) or tonumber(current_pages) or self:chapterPages(entry, chapter)
    local count = tonumber(ahead) and math.floor(ahead) or App.preloadCount(pages)
    if count == 0 then
        return skip(pages and ("the next chapter is long (" .. pages .. " pages)") or "the chapter length is unknown")
    end
    local keep, wanted = {}, {}
    for i = index + 1, math.min(#list, index + count) do
        local c = list[i]
        local n = self:chapterPages(entry, c)
        if n and n > App.PRELOAD_MAX_PAGES then break end
        keep[tostring(c.id)] = true
        if not self:isDownloaded(entry, c.id) then wanted[#wanted + 1] = c end
    end
    -- Preloads from before a jump to another chapter are no longer next.
    self.queue:cancelPreloads(entry.source, entry.manga.id, keep)
    if #wanted == 0 then return skip("the next chapters are downloaded already") end
    if Memory.low(Queue.PRELOAD_MIN_MB) then return skip("memory is short") end
    local space = dofile(HERE .. "storage.lua").space(self:downloadDir())
    if space and space.free < App.PRELOAD_MIN_FREE then return skip("storage is nearly full") end
    local queued, waiting = 0, 0
    for _, c in ipairs(wanted) do
        local ok, item, added = pcall(self.queue.enqueue, self.queue, source, entry.manga, c, { preload = true })
        if ok and added then
            queued = queued + 1
        elseif ok and item and item.status == "failed" then
            -- An earlier try failed (a network error some days ago): try again.
            if self.queue:retry(item.id) then queued = queued + 1 end
        elseif ok and item and (item.status == "queued" or item.status == "downloading") then
            waiting = waiting + 1
        end
    end
    if queued == 0 then
        return skip(waiting > 0 and "the next chapters are in the download queue already"
            or "the next chapters were cancelled in the download queue")
    end
    logger.info("mangalibrary: preloading", queued, "chapter(s) after", after)
    self.queue:start()
    return queued
end

-- The reader left the manga: its preloads that did not finish are dropped,
-- except the chapter right after the one read (opened and left again, the
-- next chapter still comes). keep_after: that chapter (or its id).
function App:cancelPreloads(entry, keep_after)
    local keep
    if keep_after then
        local id = type(keep_after) == "table" and keep_after.id or keep_after
        local list = self:visibleChapters(entry, App.sortChapters(entry.chapters or {}, false))
        for i, c in ipairs(list) do
            if tostring(c.id) == tostring(id) and list[i + 1] then
                keep = { [tostring(list[i + 1].id)] = true }
                break
            end
        end
    end
    return self.queue:cancelPreloads(entry.source, entry.manga.id, keep)
end

-- The page a chapter opens at: where it was left; a finished chapter starts
-- at page 1 (a sync may bring the last page of a chapter read on the phone).
function App:resumePage(entry, chapter_id)
    local id = tostring(chapter_id)
    if entry.read and entry.read[id] then return nil end
    return tonumber(entry.last_page and entry.last_page[id]) or nil
end

function App:openChapter(entry, chapter)
    local record = self:isDownloaded(entry, chapter.id)
    if record then
        local Reading = dofile(HERE .. "reading.lua")
        return Reading.open(self, entry, chapter, record)
    end
    -- Not downloaded: download now (priority) and open when finished.
    local source = self.sources[entry.source]
    if not source then
        -- Once the source is back, open the chapter (in the manga's new entry
        -- when it moved to the extension that replaced its source).
        local function reopen(moved)
            local target, chap = entry, chapter
            if moved then
                target, chap = moved, nil
                local n = tonumber(chapter.number)
                for _, c in ipairs(moved.chapters or {}) do
                    if n and tonumber(c.number) == n then chap = c; break end
                end
            end
            if chap and self.sources[target.source] then self:openChapter(target, chap) end
        end
        return self:goneNotice(entry, reopen, nil, "This chapter is not downloaded.\n")
    end
    -- Offline: nothing can be read online. Connect now (it says so), then
    -- open the chapter, instead of a card that waits for a connection.
    if not self:isOnline() then
        return self:needNetwork(function() self:openChapter(entry, chapter) end)
    end
    -- Read online: a temporary download that opens once its first pages are in.
    local start_page = self:resumePage(entry, chapter.id)
    local job = self:enqueue(source, entry.manga, chapter, { temporary = true, start_page = start_page })
    if not job then return end
    self:wantNetworkForQueue()
    if self.queue.prioritize then self.queue:prioritize(job.id) end
    if self.queue:isPaused() then
        self:confirm("Downloads are paused. Resume downloads to read this chapter?", "Resume", function()
            self.queue:resume()
        end)
    end
    local Popup = dofile(HERE .. "ui/progresspopup.lua")
    local pending = { key = self:entryKey(entry), chapter_id = tostring(chapter.id), start_page = start_page }
    pending.dialog = Popup.show{
        title = "Downloading " .. (chapter.title or "chapter"),
        detail = "Starting… it opens with the first pages",
        -- Dismissing means "not now": never jump into the reader later.
        on_dismiss = function() if self.pending_open == pending then self.pending_open = nil end end,
    }
    self.pending_open = pending
end

-- Navigation -------------------------------------------------------------------------
function App:top() return self.stack[#self.stack] end

-- A flashing refresh blocks the UI until the panel is done (~0.5 s on a
-- Glo): navigate with fast "ui" refreshes and flash only every few screens
-- to clear ghosting.
App.FLASH_EVERY = 6
function App:_show(screen)
    screen.closed = false
    screen.hidden_by_push = false
    screen.on_back = screen.on_back or function() self:pop() end
    if screen.covers_fullscreen ~= false then
        -- Building a page is the slow part on an e-reader (sorting, text
        -- layout, file checks), so it is not done twice:
        --  * a new screen was just built by its init;
        --  * the screen under a closed one (sort sheet, download queue,
        --    settings...) kept its drawn page, which is shown again as it is
        --    when nothing it shows changed meanwhile (uiGen).
        local gen = self:uiGen()
        if not (screen.built_fresh or (screen.reuseKept and screen:reuseKept(gen))) then
            screen:rebuild()
        end
    end
    screen.built_fresh, screen.kept_gen = nil, nil
    Memory.wakePeriodic()
    self.nav_count = (self.nav_count or 0) + 1
    UIManager:show(screen, (self.nav_count % App.FLASH_EVERY == 0) and "flashui" or "ui")
    if screen.onShown then screen:onShown() end
    -- The file browser under this screen may take taps again (main.lua).
    if self.fm_guard then UIManager:scheduleIn(0.5, function() self.fm_guard = false end) end
end

function App:push(screen)
    local top = self:top()
    if top then
        top.hidden_by_push = true
        -- Its drawn page stays for the way back (Kit.Screen:onCloseWidget).
        top.kept_gen = top.keep_on_push and not top.closed and self:uiGen() or nil
        UIManager:close(top)
    end
    self.stack[#self.stack + 1] = screen
    self:_show(screen)
end

function App:replace(screen)
    local top = table.remove(self.stack)
    if top then UIManager:close(top) end
    self.stack[#self.stack + 1] = screen
    self:_show(screen)
end

function App:pop()
    local top = table.remove(self.stack)
    if top then UIManager:close(top) end
    local prev = self:top()
    if prev then self:_show(prev)
    else self:onExitApp() end
end

-- Closes the screens above stack depth `n` without showing any of them: the
-- next screen pushed then has the one at depth n to go back to.
function App:unwind(n)
    for i = #self.stack, n + 1, -1 do
        local screen = table.remove(self.stack)
        screen.hidden_by_push = false -- its jobs stop with it
        UIManager:close(screen)
    end
end

function App:closeAll()
    self.covers:stop()
    for i = #self.stack, 1, -1 do UIManager:close(self.stack[i]) end
    self.stack = {}
end

-- Root tab screens replace the whole stack.
function App:showTab(id, opts)
    self.covers:stop()
    for i = #self.stack, 1, -1 do UIManager:close(self.stack[i]) end
    self.stack = {}
    local module = ({ library = "library", updates = "updates", history = "history",
        browse = "browse", more = "more" })[id] or "library"
    local Screen = dofile(HERE .. "ui/" .. module .. ".lua")
    -- The library's title bar also shows the download queue (Kit topBar).
    local screen = Screen:new{ app = self, opts = opts, queue_status_line = module == "library" }
    self.stack[1] = screen
    self.current_tab = id
    self:_show(screen)
end

function App:open(module, args)
    local Screen = dofile(HERE .. "ui/" .. module .. ".lua")
    args = args or {}
    args.app = self
    local screen = Screen:new(args)
    self:push(screen)
    return screen
end

function App:home()
    if #self.stack > 0 then
        local top = self:top()
        UIManager:close(top)
        self:_show(top)
        self:autoStartQueue("app opened")
        return
    end
    self:showTab("library")
    if self:offerSettingsFile() then return end
    UIManager:scheduleIn(1, function() self:autoSync("open") end)
    self:autoStartQueue("app opened")
end

--- A settings file copied to the device (configimport.lua CI.DEFAULT_PATHS:
-- mangalibrary-config.json at the top of a Kobo) is offered when KomaHon
-- opens: the import screen shows what it changes and asks before applying.
-- Each file is offered once; Settings → Data and storage imports it later.
-- Looked for once per start (a missing file is a slow question on FAT).
function App:offerSettingsFile()
    if self.settings_file_checked then return false end
    self.settings_file_checked = true
    local ok, CI = pcall(dofile, HERE .. "configimport.lua")
    if not ok then return false end
    local found, path, stamp = pcall(CI.newFile, self.settings)
    if not found or not path then return false end
    CI.markOffered(self.settings, stamp)
    self:saveSettings()
    self:open("backup", { mode = "import", path = path, auto = true })
    return true
end

-- Leaving the manga UI (back on the root): go to KOReader's file browser.
function App:onExitApp()
    self.covers:stop()
    self.stack = {}
end

function App:exitToSystem()
    local function quit()
        -- The queue first: stopping it marks the running download as
        -- waiting, and the flush must write that.
        self.queue:stop()
        self:flush()
        self:closeAll()
        local FileManager = require("apps/filemanager/filemanager")
        if FileManager.instance then FileManager.instance:onClose() end
        UIManager:quit()
    end
    if self.queue:hasPending() then
        self:confirm("Downloads are still running. Exit and resume them next time?", "Exit", quit)
    else quit() end
end

-- Dialog helpers ---------------------------------------------------------------------
-- A task that could not start for lack of memory: the reader was told once
-- for all of them (memory.lua), so the screens' own "... failed: Could not
-- start background task" messages are only logged.
local function start_failure(text)
    if not tostring(text):find(Async.START_ERROR, 1, true) then return false end
    logger.info("mangalibrary: not shown:", (tostring(text):gsub("\n+", " / ")):sub(1, 200))
    return true
end
function App:message(text, timeout)
    text = tostring(text)
    if start_failure(text) then return end
    -- What the user saw, for "Send logs": in crash.log and the last 20 here.
    logger.info("mangalibrary: message:", (text:gsub("\n+", " / ")):sub(1, 300))
    self.recent_messages = self.recent_messages or {}
    local list = self.recent_messages
    list[#list + 1] = { time = os.time(), text = text:sub(1, 300) }
    if #list > 20 then table.remove(list, 1) end
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end
-- A short note that goes away by itself. It never takes a tap for itself
-- (`toast`): a tap while it shows closes it and reaches what is under it.
function App:toast(text)
    if start_failure(text) then return end
    UIManager:show(InfoMessage:new{ text = tostring(text), timeout = 2, no_refresh_on_close = false, toast = true })
end
--- A message that stays until the returned function is called.
function App:working(text)
    text = tostring(text)
    logger.info("mangalibrary: working:", text)
    local msg = InfoMessage:new{ text = text }
    UIManager:show(msg)
    pcall(UIManager.forceRePaint, UIManager)
    return function()
        if msg then UIManager:close(msg); msg = nil end
    end
end
-- The question is closed before ok_cb runs: what the answer starts (a
-- progress popup, a screen) must not appear on top of it.
function App:confirm(text, ok_text, ok_cb, cancel_cb)
    local box
    box = ConfirmBox:new{ text = text, ok_text = ok_text or "OK",
        ok_callback = function()
            UIManager:close(box)
            if ok_cb then ok_cb() end
        end, cancel_callback = cancel_cb }
    UIManager:show(box)
    return box
end
function App:input(title, value, cb, opts)
    opts = opts or {}
    local dialog
    dialog = InputDialog:new{
        title = title, input = value or "", input_hint = opts.hint,
        text_type = opts.password and "password" or nil,
        input_type = opts.number and "number" or nil,
        description = opts.description,
        buttons = {{
            { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
            { text = opts.ok or "OK", is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                UIManager:close(dialog)
                cb(text)
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end
-- items: {{ text=, callback=, enabled= }} shown as a vertical button list.
function App:menu(title, items)
    local dialog
    local buttons = {}
    for _, item in ipairs(items) do
        if item.text then
            local cb = item.callback
            buttons[#buttons + 1] = {{ text = item.text, enabled = item.enabled ~= false, align = "left",
                callback = function()
                    UIManager:close(dialog)
                    if cb then cb() end
                end }}
        end
    end
    dialog = ButtonDialog:new{ title = title, title_align = "left", buttons = buttons }
    UIManager:show(dialog)
    return dialog
end

return App
