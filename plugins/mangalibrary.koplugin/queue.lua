-- Persistent manga download queue: one worker fork per chapter, one at a
-- time unless options.parallel() allows up to Queue.MAX_PARALLEL. The forks
-- run network and archive I/O; only the parent process changes LuaSettings
-- and the library.
local ffiutil = require("ffi/util")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local HTTP = dofile(HERE .. "http.lua")
local Download = dofile(HERE .. "download.lua")
local Memory = dofile(HERE .. "memory.lua")

local Queue = {}
Queue.__index = Queue
Queue.MAX_ITEMS = 300
Queue.MAX_NEXT = 20
Queue.MAX_SECONDS = Download.MAX_SECONDS + 120
Queue.POLL_SECONDS = 0.5
Queue.SPAWN_TRIES = 4           -- starts of one chapter's worker before it fails
Queue.SPAWN_RETRY_SECONDS = 30
Queue.PRELOAD_MIN_MB = 48       -- available memory below which preloads wait
Queue.PRELOAD_SECONDS = 7 * 24 * 3600      -- a preloaded chapter nobody read
Queue.PRELOAD_READ_SECONDS = 24 * 3600     -- ... and one that was read
Queue.MAX_PARALLEL = 3
Queue.KEEP_ENDED_SECONDS = 24 * 3600      -- finished and cancelled rows leave the list after a day

-- A row reached its end (done, failed, cancelled): when, for pruneEnded.
local function ended(item, status)
    item.status = status
    item.ended = os.time()
end

local function compact(value)
    return tostring(value or ""):gsub("[%z\r\n]", " "):sub(1, 500)
end

local function atomic(path, value)
    local part = path .. ".part"
    local file = assert(io.open(part, "wb"))
    local ok, err = file:write(value)
    local closed, close_err = file:close()
    assert(ok, err)
    assert(closed, close_err)
    assert(os.rename(part, path))
end

local function read_file(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local value = file:read("*a")
    file:close()
    return value
end

local function identity(source_id, manga_id, chapter_id)
    return tostring(source_id) .. ":" .. tostring(manga_id) .. ":" .. tostring(chapter_id)
end

local function copy_fields(value, fields)
    local copy = {}
    for _, key in ipairs(fields) do
        local field = value[key]
        if type(field) == "string" or type(field) == "number" then copy[key] = field end
    end
    return copy
end

local function sort_chapters(chapters)
    local ordered = {}
    for index, chapter in ipairs(chapters) do
        ordered[#ordered + 1] = { chapter = chapter, index = index }
    end
    -- Sources often return newest first. Numeric chapters are ordered oldest
    -- first, with source order reversed for missing/equal numbers. Missing
    -- numbers cannot be accurately mapped to reading progress.
    table.sort(ordered, function(a, b)
        local an, bn = tonumber(a.chapter.number), tonumber(b.chapter.number)
        if an and bn and an ~= bn then return an < bn end
        if an and not bn then return true end
        if bn and not an then return false end
        return a.index > b.index
    end)
    return ordered
end

-- `read` is a map keyed by exact source chapter ID. Without it, this selects
-- the next not-downloaded chapters, and the UI must label them that way.
function Queue.nextUnread(chapters, entry, count, queued)
    count = math.min(Queue.MAX_NEXT, math.max(0, math.floor(tonumber(count) or 5)))
    local selected, seen = {}, {}
    local downloads = entry and entry.downloads or {}
    local read = entry and entry.read or {}
    if count == 0 then return selected, next(read or {}) ~= nil end
    for _, row in ipairs(sort_chapters(chapters)) do
        local chapter = row.chapter
        local id = chapter.id and tostring(chapter.id)
        local download = id and downloads and downloads[id]
        local already = id and queued and queued[id]
        if id and not seen[id] and not read[id] and not already
            and not (download and download.path and lfs.attributes(download.path, "mode") == "file") then
            selected[#selected + 1] = chapter
            seen[id] = true
            if #selected >= count then break end
        end
    end
    return selected, next(read or {}) ~= nil
end

function Queue.new(options)
    assert(options and options.settings and options.library and options.sources,
        "Queue needs settings, library and sources")
    local self = setmetatable({
        settings = options.settings, library = options.library,
        sources = options.sources, on_change = options.on_change,
        root = options.root or function() return options.settings:readSetting("download_dir") or "/mnt/onboard/Manga" end,
        download = options.download or Download,
        http_factory = options.http_factory or HTTP.new,
        items = options.settings:readSetting("download_queue") or {},
        paused = options.settings:readSetting("download_paused") or false,
        -- Why it is paused ("storage": it stopped itself), kept over restarts.
        storage_full = options.settings:readSetting("download_paused") and
            options.settings:readSetting("download_paused_reason") == "storage" or nil,
        sequence = options.settings:readSetting("download_queue_sequence") or 0,
        worker = nil, workers = {}, tick_scheduled = false, started = false,
        parallel = options.parallel,
    }, Queue)
    -- A process cannot survive KOReader restart in a controlled way. Its page
    -- checkpoints can, so interrupted work is queued for a fresh attempt.
    local changed = false
    for _, item in ipairs(self.items) do
        if item.status == "downloading" or item.status == "building" then
            item.status, item.message = "queued", "Resuming after restart"
            changed = true
        elseif (item.status == "done" or item.status == "cancelled" or item.status == "failed") and not item.ended then
            item.ended = os.time() -- rows from before the stamp: a day from now
            changed = true
        end
    end
    if self:pruneEnded() > 0 then changed = true end
    if changed then self:_save() end
    return self
end

function Queue:_save()
    self.settings:saveSetting("download_queue", self.items)
    self.settings:saveSetting("download_queue_sequence", self.sequence)
    -- (Never the library: it has its own files, and a copy left in the
    -- settings file would be taken for an old-format library at the next
    -- start and replace everything saved since.)
    self.settings:flush()
    if self.on_change then self.on_change(self.items) end
end

function Queue:list() return self.items end

-- The running workers. `self.worker` is the first of them (nil: none), so
-- code that only asks "is anything downloading" reads that.
function Queue:_workerList()
    local list = self.workers
    if not list then list = {}; self.workers = list end
    if not self.worker then
        for i = #list, 1, -1 do list[i] = nil end
        return list
    end
    for _, w in ipairs(list) do
        if w == self.worker then return list end
    end
    table.insert(list, 1, self.worker)
    return list
end
function Queue:_dropWorker(worker)
    local list = self:_workerList()
    for i = #list, 1, -1 do
        if list[i] == worker then table.remove(list, i) end
    end
    self.worker = list[1]
end
function Queue:_workerFor(item)
    for _, w in ipairs(self:_workerList()) do
        if w.item == item then return w end
    end
end
local function terminate(worker)
    if worker and not worker.terminated then
        ffiutil.terminateSubProcess(worker.pid)
        worker.terminated = true
    end
end
function Queue:running() return #self:_workerList() end

-- How many chapters download at once (1 to MAX_PARALLEL).
function Queue:parallelLimit()
    local n = self.parallel and tonumber(self.parallel()) or 1
    return math.max(1, math.min(Queue.MAX_PARALLEL, math.floor(n or 1)))
end

-- Rows that ended (done, cancelled) more than KEEP_ENDED_SECONDS ago leave
-- the list; their files and the library are untouched. A failed chapter
-- stays for a retry, except one that was only read online or preloaded.
-- Returns how many left (the caller saves).
function Queue:pruneEnded(now)
    now = now or os.time()
    local removed = 0
    for index = #self.items, 1, -1 do
        local item = self.items[index]
        local old = item.ended and now - item.ended >= Queue.KEEP_ENDED_SECONDS
        if old and (item.status == "done" or item.status == "cancelled"
            or (item.status == "failed" and (item.temporary or item.preload))) then
            table.remove(self.items, index)
            removed = removed + 1
        end
    end
    return removed
end

-- Chapters opened to read online (temporary) that never finished are left
-- from an earlier session: nobody waits for them any more. Returns how many
-- left the queue.
function Queue:dropStaleTemporary()
    local removed = 0
    for index = #self.items, 1, -1 do
        local item = self.items[index]
        if item.temporary and item.status ~= "done" and not self:_workerFor(item) then
            table.remove(self.items, index)
            removed = removed + 1
        end
    end
    if removed > 0 then self:_save() end
    return removed
end

-- Clear terminal non-error queue history only. Published CBZ files and the
-- saved manga library are untouched; failed jobs remain visible for retry.
function Queue:clearFinished()
    local removed = 0
    for index = #self.items, 1, -1 do
        local status = self.items[index].status
        if status == "done" or status == "cancelled" then
            table.remove(self.items, index)
            removed = removed + 1
        end
    end
    if removed > 0 then self:_save() end
    return removed
end

function Queue:hasPending()
    for _, item in ipairs(self.items) do
        if item.status == "queued" or item.status == "downloading" then return true end
    end
    return false
end

function Queue:activeCount()
    return self:running()
end

-- opts.temporary: "read online" download, removed again after
-- Queue.TEMPORARY_SECONDS unless the user downloads it for real.
Queue.TEMPORARY_SECONDS = 24 * 3600
function Queue:enqueue(source, manga, chapter, opts)
    assert(source and source.id and manga and manga.id and chapter and chapter.id,
        "A source, manga and chapter are required")
    local temporary = opts and opts.temporary and true or nil
    local preload = opts and opts.preload and true or nil
    local start_page = opts and tonumber(opts.start_page)
    if start_page and start_page < 2 then start_page = nil end
    local key = identity(source.id, manga.id, chapter.id)
    for _, item in ipairs(self.items) do
        if item.key == key then
            -- Read online from a saved page: that page first (a worker
            -- already running only looks at it when it starts).
            if start_page and item.status == "queued" then item.start_page = start_page; self:_save() end
            -- An explicit download keeps a chapter that was queued for reading
            -- online or preloaded. A preloaded one opened for reading stays a
            -- preload (kept longer than a chapter read online).
            if not temporary and not preload and (item.temporary or item.preload) then
                item.temporary, item.preload = nil, nil
                self:_save()
            end
            if preload and (item.status == "failed" or item.status == "cancelled") then return item, false end
            if item.status == "failed" or item.status == "cancelled" then
                self:retry(item.id)
            elseif item.status == "done" and (not item.path or lfs.attributes(item.path, "mode") ~= "file") then
                item.status, item.path, item.message = "queued", nil, "Archive missing; downloading again"
                item.ended = nil
                self:_save()
                self:_schedule()
            end
            return item, false
        end
    end
    -- Finished jobs are already indexed by library. Bound queue history
    -- without making the device permanently unable to download new chapters.
    while #self.items >= Queue.MAX_ITEMS do
        local removable
        for index, previous in ipairs(self.items) do
            if previous.status == "done" then removable = index; break end
        end
        if not removable then
            for index, previous in ipairs(self.items) do
                if previous.status == "cancelled" then removable = index; break end
            end
        end
        assert(removable, "Download queue is full (100 unfinished chapters)")
        table.remove(self.items, removable)
    end
    self.sequence = self.sequence + 1
    local item = {
        id = tostring(self.sequence), key = key, source_id = source.id,
        manga = copy_fields(manga, { "id", "title", "url", "suwayomi_id" }),
        chapter = copy_fields(chapter, { "id", "title", "number", "url", "suwayomi_id", "source_url" }),
        status = "queued", done = 0, total = 0, message = preload and "Preloading next" or "Waiting", error = nil,
        temporary = temporary, preload = preload, start_page = start_page,
    }
    self.items[#self.items + 1] = item
    self:_save()
    self:_schedule()
    return item, true
end

function Queue:enqueueNextUnread(source, manga, chapters, entry, count)
    local pending = {}
    for _, item in ipairs(self.items) do
        if item.chapter and
            (item.status == "queued" or item.status == "downloading"
            or (item.status == "done" and item.path and lfs.attributes(item.path, "mode") == "file")) then
            if item.source_id == source.id and tostring(item.manga.id) == tostring(manga.id) then
                pending[tostring(item.chapter.id)] = true
            end
        end
    end
    local selected, has_read_status = Queue.nextUnread(chapters, entry, count, pending)
    for _, chapter in ipairs(selected) do self:enqueue(source, manga, chapter) end
    return selected, has_read_status
end

function Queue:retry(id)
    for _, item in ipairs(self.items) do
        if item.id == tostring(id) and (item.status == "failed" or item.status == "cancelled") then
            item.status, item.error, item.message = "queued", nil, "Waiting to resume"
            item.ended = nil
            self:_save()
            self:_schedule()
            return true
        end
    end
    return false
end

function Queue:cancel(id)
    for _, item in ipairs(self.items) do
        if item.id == tostring(id) and (item.status == "queued" or item.status == "downloading") then
            ended(item, "cancelled")
            item.message = "Cancelled; completed pages kept for retry"
            terminate(self:_workerFor(item))
            self:_save()
            self:_schedule()
            return true
        end
    end
    return false
end

-- Drop the preloads of one manga (the reader left it): the ones waiting, and
-- the one downloading (its finished pages stay for a later download).
-- keep: chapter ids to leave alone.
function Queue:cancelPreloads(source_id, manga_id, keep)
    local removed = 0
    for index = #self.items, 1, -1 do
        local item = self.items[index]
        if item.preload and not item.temporary and item.source_id == source_id
            and tostring(item.manga.id) == tostring(manga_id)
            and (item.status == "queued" or item.status == "downloading")
            and not (keep and keep[tostring(item.chapter.id)]) then
            local worker = self:_workerFor(item)
            if worker then
                item.status = "cancelled"
                terminate(worker)
            end
            table.remove(self.items, index)
            removed = removed + 1
        end
    end
    if removed > 0 then
        self:_save()
        self:_schedule()
    end
    return removed
end

-- Pause keeps queued jobs; the running chapter stops and resumes later from
-- its verified page files.
function Queue:pause()
    self.paused = true
    self.storage_full = nil
    self.settings:saveSetting("download_paused", true)
    self.settings:saveSetting("download_paused_reason", "user")
    for _, worker in ipairs(self:_workerList()) do
        local item = worker.item
        if item.status == "downloading" or item.status == "building" then
            item.status, item.message = "queued", "Paused"
        end
        terminate(worker)
    end
    self:_save()
    self:_schedule()
end
-- The storage is full: the chapter goes back to the waiting ones (its
-- verified pages stay on disk) and the queue pauses until the reader
-- resumes it. on_storage_full(free) is told once per stop.
function Queue:_storageFull(item, free)
    if item then
        item.status, item.error = "queued", nil
        item.message = "Paused: storage is full"
    end
    for _, worker in ipairs(self:_workerList()) do
        if worker.item ~= item and (worker.item.status == "downloading" or worker.item.status == "building") then
            worker.item.status, worker.item.message = "queued", "Paused: storage is full"
            terminate(worker)
        end
    end
    self.storage_full = true
    self.paused = true
    self.settings:saveSetting("download_paused", true)
    self.settings:saveSetting("download_paused_reason", "storage")
    self:_save()
    if self.on_storage_full then self.on_storage_full(free, item) end
end

-- Free bytes where downloads go (nil: unknown).
function Queue:freeSpace()
    local ok, root = pcall(self.root)
    if not ok or type(root) ~= "string" then return nil end
    return self.download.free_space and self.download.free_space(root) or Download.free_space(root)
end

function Queue:resume()
    self.storage_full = nil
    self.paused = false
    self.settings:saveSetting("download_paused", false)
    self.settings:delSetting("download_paused_reason")
    self:_save()
    self:_schedule()
end
function Queue:isPaused() return self.paused end

local function index_of(items, id)
    for i, item in ipairs(items) do if item.id == tostring(id) then return i end end
end
-- Move a job to the front of the waiting jobs (e.g. "read now").
function Queue:prioritize(id)
    local i = index_of(self.items, id)
    if not i then return end
    local item = table.remove(self.items, i)
    local pos = 1
    for j, other in ipairs(self.items) do
        if other.status == "downloading" or other.status == "building" then pos = j + 1 end
    end
    table.insert(self.items, pos, item)
    self:_save()
    self:_schedule()
end
function Queue:moveToEnd(id)
    local i = index_of(self.items, id)
    if not i then return end
    local item = table.remove(self.items, i)
    self.items[#self.items + 1] = item
    self:_save()
end
function Queue:cancelAll()
    local n = 0
    for _, item in ipairs(self.items) do
        if item.status == "queued" or item.status == "downloading" then
            ended(item, "cancelled")
            item.message = "Cancelled"
            n = n + 1
        end
    end
    for _, worker in ipairs(self:_workerList()) do terminate(worker) end
    self:_save()
    self:_schedule()
    return n
end
-- Remove cancelled/failed entries entirely (they keep partial pages on disk).
function Queue:remove(id)
    local i = index_of(self.items, id)
    if not i then return end
    local item = self.items[i]
    if item.status == "downloading" then self:cancel(id) end
    table.remove(self.items, i)
    self:_save()
end

function Queue:start()
    self.started = true
    self:_schedule()
end

-- Called before leaving KOReader. An interrupted chapter resumes from its
-- verified page files next time; no child is deliberately left downloading.
function Queue:stop()
    self.started = false
    local list = self:_workerList()
    for _, worker in ipairs(list) do
        local item = worker.item
        if item.status == "downloading" then
            item.status, item.message = "queued", "Paused for KOReader exit; will resume"
            self:_save()
        end
        terminate(worker)
    end
    if #list > 0 then self:_schedule() end -- collect children if UIManager remains alive briefly
end

function Queue:_schedule()
    local running = self:running() > 0
    if (not self.started and not running) or self.tick_scheduled then return end
    local pending = running
    if not pending then
        for _, item in ipairs(self.items) do
            if item.status == "queued" then pending = true; break end
        end
    end
    if not pending then return end -- no idle timer / wakeups
    self.tick_scheduled = true
    UIManager:scheduleIn(running and Queue.POLL_SECONDS or 0, function()
        self.tick_scheduled = false
        if self:running() > 0 then self:_poll() else self:_next() end
    end)
end

function Queue:_next()
    if self.paused then return end
    local limit = self:parallelLimit()
    if self:running() >= limit then return end
    if self.spawn_wait_until and os.time() < self.spawn_wait_until then return end
    self.spawn_wait_until = nil
    -- Offline: wait (the app restarts the queue when Wi-Fi connects).
    if self.is_online and not self.is_online() then
        self.waiting_network = true
        return
    end
    self.waiting_network = false
    -- Preloads are a convenience: they wait while memory is short (a worker
    -- is a copy of the whole process), chapters asked for do not.
    local low = Memory.low(Queue.PRELOAD_MIN_MB)
    local held = false
    for _, item in ipairs(self.items) do
        -- A second or third worker (each a copy of the whole process) only
        -- while memory is not short.
        if self:running() >= limit or (self:running() > 0 and low) then break end
        if item.status == "queued" and item.preload and not item.temporary and low then
            held = true
        elseif item.status == "queued" then
            local source = self.sources[item.source_id]
            if not source or type(source.pages) ~= "function" then
                ended(item, "failed")
                item.error = "Source adapter is unavailable"
                item.message = item.error
                self:_save()
            else
                -- No worker (a copy of the whole process) for a chapter
                -- that could not be saved anyway.
                local free = self:freeSpace()
                if free and free < Download.RESERVE_BYTES then
                    self:_storageFull(item, free)
                    return
                end
                if not self:_spawn(item, source) then return end
            end
        end
    end
    if held and not self.preload_retry then
        self.preload_retry = true
        UIManager:scheduleIn(Queue.SPAWN_RETRY_SECONDS, function()
            self.preload_retry = false
            self:_schedule()
        end)
    end
end

function Queue:_spawn(item, source)
    local stamp = tostring(os.time()) .. "-" .. item.id
    local base = (self.settings.file or "/tmp/mangalibrary") .. ".queue-" .. stamp
    local progress_path, result_path = base .. ".progress", base .. ".result"
    local root = self.root()
    local download, http_factory = self.download, self.http_factory
    local pid, err = Memory.fork(function()
        local ok, result = pcall(function()
            local http = http_factory() -- never use the UI's modal HTTP executor in a child
            local pages = source:pages(http, item.chapter, item.manga)
            return download.run(http, item.source_id, item.manga, item.chapter, pages, root,
                function(done, total, message)
                    -- Progress is only shown: a full storage must not stop
                    -- the chapter here (download.run checks for room itself).
                    if not pcall(atomic, progress_path, tostring(done) .. "\t" .. tostring(total) .. "\n" .. compact(message)) then
                        os.remove(progress_path .. ".part")
                    end
                    return true
                end, item.start_page)
        end)
        local prefix = ok and "OK\n" or "ERR\n"
        pcall(atomic, result_path, prefix .. tostring(result))
    end, nil, "download")
    if not pid then
        -- No memory for a worker right now: the chapter stays queued and is
        -- tried again later (the reader is told once, memory.lua). Only a
        -- chapter that keeps failing to start is given up.
        item.spawn_failures = (item.spawn_failures or 0) + 1
        if Memory.isMemoryError(err) and item.spawn_failures < Queue.SPAWN_TRIES then
            item.message = "Waiting for free memory"
            Memory.forkFailed(err)
            self.spawn_wait_until = os.time() + Queue.SPAWN_RETRY_SECONDS
            self:_save()
            UIManager:scheduleIn(Queue.SPAWN_RETRY_SECONDS, function() self:_schedule() end)
            return false
        end
        item.spawn_failures = nil
        ended(item, "failed")
        item.error = "Could not start download worker: " .. compact(err)
        item.message = item.error
        self:_save()
        self:_schedule()
        return false
    end
    item.spawn_failures = nil
    item.status, item.done, item.total = "downloading", 0, 0
    item.message, item.error = "Starting", nil
    local worker = { item = item, pid = pid, progress = progress_path,
        result = result_path, started = os.time(), last_progress = nil }
    local list = self:_workerList()
    list[#list + 1] = worker
    self.worker = list[1]
    UIManager:preventStandby()
    self:_save()
    self:_schedule()
    return true
end

function Queue:_poll()
    local list = self:_workerList()
    if #list == 0 then return self:_schedule() end
    local copy = {}
    for i, w in ipairs(list) do copy[i] = w end
    for _, worker in ipairs(copy) do
        if self:_pollWorker(worker) == "storage" then break end
    end
    -- Free slots: the next chapters start.
    if self.started and self:running() < self:parallelLimit() then self:_next() end
    self:_schedule()
end

-- One worker: progress, time limit, result. Returns "storage" when the
-- storage filled up (the queue paused).
function Queue:_pollWorker(worker)
    local item = worker.item
    local progress = read_file(worker.progress)
    if progress and progress ~= worker.last_progress and item.status == "downloading" then
        worker.last_progress = progress
        local done, total, message = progress:match("^(%d+)\t(%d+)\n(.*)$")
        if done then
            item.done, item.total, item.message = tonumber(done), tonumber(total), message
            -- Screens hear of every page. The settings file is not written
            -- for it (a restart counts the pages on disk again), only when
            -- a chapter starts or ends: rewriting it every other second
            -- held up page turns while reading online.
            if self.on_change then self.on_change(self.items) end
        end
    end
    if os.time() - worker.started > Queue.MAX_SECONDS and not worker.terminated then
        terminate(worker)
        ended(item, "failed")
        item.error = "Download reached its 32-minute time limit"
        item.message = item.error
        self:_save()
    end
    if not ffiutil.isSubProcessDone(worker.pid) then return end
    local result = read_file(worker.result)
    local full_free
    if item.status == "downloading" then
        if result and result:sub(1, 3) == "OK\n" then
            local path = result:sub(4)
            if lfs.attributes(path, "mode") == "file" then
                local key = item.source_id .. ":" .. tostring(item.manga.id)
                local entry = self.library[key] or { source = item.source_id, manga = item.manga, downloads = {} }
                entry.downloads = entry.downloads or {}
                -- A preloaded chapter is a download like any other, with a
                -- day after which it is removed again (App:pruneTemporary).
                local preloaded = item.preload and true or nil
                entry.downloads[tostring(item.chapter.id)] = {
                    path = path, title = item.chapter.title, number = item.chapter.number,
                    temporary = not preloaded and item.temporary or nil,
                    preloaded = preloaded,
                    expires = (preloaded and (os.time() + Queue.PRELOAD_SECONDS))
                        or (item.temporary and (os.time() + Queue.TEMPORARY_SECONDS)) or nil,
                    pages = tonumber(item.total) and item.total > 0 and item.total or nil,
                }
                self.library[key] = entry
                if self.on_entry then self.on_entry(entry) end
                ended(item, "done")
                item.path = path
                item.message = preloaded and "Preloaded; removed a day after it was read"
                    or item.temporary and "Read online; removed after a day" or "Downloaded"
            else
                ended(item, "failed")
                item.error = "Archive was not found after download"
                item.message = item.error
            end
        else
            local why = result and result:sub(5) or "Worker stopped without a result"
            local free = self:freeSpace()
            -- (Without room the worker may not even get its result out.)
            if Download.isStorageFull(why) or (free and free < Download.RESERVE_BYTES) then
                full_free = free or -1
                require("logger").warn("mangalibrary: storage full:", compact(why))
            else
                ended(item, "failed")
                item.error = compact(why)
                item.message = item.error
            end
        end
    end
    os.remove(worker.progress)
    os.remove(worker.progress .. ".part")
    os.remove(worker.result)
    os.remove(worker.result .. ".part")
    self:_dropWorker(worker)
    UIManager:allowStandby()
    if full_free then
        self:_storageFull(item, full_free >= 0 and full_free or nil)
        return "storage"
    end
    self:_save()
end

return Queue
