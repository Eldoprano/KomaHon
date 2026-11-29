-- Persistent, single-worker manga download queue. The fork runs network and
-- archive I/O; only the parent process changes LuaSettings and the library.
local ffiutil = require("ffi/util")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local HTTP = dofile(HERE .. "http.lua")
local Download = dofile(HERE .. "download.lua")
local Volume = dofile(HERE .. "volume.lua")
local LibraryFile = dofile(HERE .. "libraryfile.lua")

local Queue = {}
Queue.__index = Queue
Queue.MAX_ITEMS = 300
Queue.MAX_NEXT = 20
Queue.MAX_VOLUME_CHAPTERS = Volume.MAX_CHAPTERS
Queue.MAX_SECONDS = Download.MAX_SECONDS + 120
Queue.POLL_SECONDS = 0.5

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
        sequence = options.settings:readSetting("download_queue_sequence") or 0,
        worker = nil, tick_scheduled = false, started = false,
    }, Queue)
    -- A process cannot survive KOReader restart in a controlled way. Its page
    -- checkpoints can, so interrupted work is queued for a fresh attempt.
    local changed = false
    for _, item in ipairs(self.items) do
        if item.status == "downloading" then
            item.status, item.message = "queued", "Resuming after restart"
            changed = true
        elseif item.status == "done" and item.kind ~= "volume" and item.chapter then
            local entry = self.library[item.source_id .. ":" .. tostring(item.manga.id)]
            local record = entry and entry.downloads and entry.downloads[tostring(item.chapter.id)]
            if record and record.volume_member and record.path and item.path ~= record.path
                and lfs.attributes(record.path, "mode") == "file" then
                item.path, item.message = record.path, "In volume"
                changed = true
            end
        end
    end
    if changed then self:_save() end
    return self
end

function Queue:_save()
    self.settings:saveSetting("download_queue", self.items)
    self.settings:saveSetting("download_queue_sequence", self.sequence)
    self.settings:saveSetting("library", self.library)
    self.settings:flush()
    if self.on_change then self.on_change(self.items) end
end

function Queue:list() return self.items end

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

-- Report gaps in source chapter numbering before a volume starts downloading.
-- Fractional chapter labels (such as 1.5) do not imply missing chapters.
function Queue.numberGaps(chapters)
    local gaps = {}
    for index = 2, #chapters do
        local previous = tonumber(chapters[index - 1].number)
        local current = tonumber(chapters[index].number)
        if previous and current and previous % 1 == 0 and current % 1 == 0
            and current > previous + 1 then
            gaps[#gaps + 1] = { first = previous + 1, last = current - 1 }
        end
    end
    return gaps
end

function Queue:hasPending()
    for _, item in ipairs(self.items) do
        if item.status == "queued" or item.status == "downloading" then return true end
    end
    return false
end

function Queue:activeCount()
    return self.worker and 1 or 0
end

local function is_volume_path(path)
    return type(path) == "string" and path:match("/Volume %d+ %- [^/]+%.cbz$") ~= nil
end

local function belongs(item, source, manga)
    return item.source_id == source.id and item.manga
        and tostring(item.manga.id) == tostring(manga.id)
end

-- A volume reserves exact chapter IDs before any network work. Repeated taps
-- therefore reserve the following group rather than building duplicates.
function Queue:selectVolume(source, manga, chapters, entry, count)
    assert(source and source.id and manga and manga.id and type(chapters) == "table",
        "Source, manga and chapters are required")
    count = tonumber(count)
    assert(count and count == math.floor(count) and count >= 1
        and count <= Queue.MAX_VOLUME_CHAPTERS,
        "Choose 1 to " .. Queue.MAX_VOLUME_CHAPTERS .. " chapters per volume")
    local reserved = {}
    for _, item in ipairs(self.items) do
        if item.kind == "volume" and item.status ~= "cancelled"
            and belongs(item, source, manga) then
            for _, member in ipairs(item.members or {}) do
                reserved[tostring(member.id)] = true
            end
        end
    end
    local downloads = entry and entry.downloads or {}
    local selected, seen = {}, {}
    for _, row in ipairs(sort_chapters(chapters)) do
        local chapter = row.chapter
        local id = chapter.id and tostring(chapter.id)
        local record = id and downloads and downloads[id]
        local already_grouped = record and (record.volume_member or is_volume_path(record.path))
        -- A read chapter with no saved CBZ need not be fetched again; a saved
        -- chapter can still join a volume without changing its Nickel record.
        local read_without_file = id and entry and entry.read and entry.read[id]
            and not (record and record.path and lfs.attributes(record.path, "mode") == "file")
        if id and not seen[id] and not reserved[id] and not already_grouped
            and not read_without_file then
            selected[#selected + 1] = chapter
            seen[id] = true
            if #selected >= count then break end
        end
    end
    return selected
end

function Queue:enqueueVolume(source, manga, chapters, entry, count)
    local selected = self:selectVolume(source, manga, chapters, entry, count)
    if #selected == 0 then return nil, selected end
    local downloads = entry and entry.downloads or {}
    local needed = 1 -- the volume job itself
    for _, chapter in ipairs(selected) do
        local record = downloads and downloads[tostring(chapter.id)]
        if not (record and record.path and lfs.attributes(record.path, "mode") == "file") then
            local key = identity(source.id, manga.id, chapter.id)
            local existing = false
            for _, item in ipairs(self.items) do
                if item.key == key then existing = true; break end
            end
            if not existing then needed = needed + 1 end
        end
    end
    local removable = 0
    for _, item in ipairs(self.items) do
        if item.status == "done" or item.status == "cancelled" then removable = removable + 1 end
    end
    assert(#self.items - removable + needed <= Queue.MAX_ITEMS,
        "Queue is full; finish or clear earlier jobs before adding a volume")
    for _, chapter in ipairs(selected) do
        local record = downloads and downloads[tostring(chapter.id)]
        if not (record and record.path and lfs.attributes(record.path, "mode") == "file") then
            self:enqueue(source, manga, chapter)
        end
    end
    while #self.items >= Queue.MAX_ITEMS do
        local removable
        for index, previous in ipairs(self.items) do
            if previous.status == "done" or previous.status == "cancelled" then
                removable = index; break
            end
        end
        assert(removable, "Queue is full; clear or finish earlier jobs first")
        table.remove(self.items, removable)
    end
    self.sequence = self.sequence + 1
    local members = {}
    for _, chapter in ipairs(selected) do
        members[#members + 1] = copy_fields(chapter, { "id", "title", "number", "url" })
    end
    local item = {
        id = tostring(self.sequence), kind = "volume",
        key = "volume:" .. tostring(self.sequence), source_id = source.id,
        manga = copy_fields(manga, { "id", "title", "url" }),
        members = members, status = "queued", done = 0, total = 0,
        message = "Waiting for " .. #members .. " chapter(s)", error = nil,
    }
    self.items[#self.items + 1] = item
    self:_save()
    self:_schedule()
    return item, selected
end

-- opts.temporary: "read online" download, removed again after
-- Queue.TEMPORARY_SECONDS unless the user downloads it for real.
Queue.TEMPORARY_SECONDS = 24 * 3600
function Queue:enqueue(source, manga, chapter, opts)
    assert(source and source.id and manga and manga.id and chapter and chapter.id,
        "A source, manga and chapter are required")
    local temporary = opts and opts.temporary and true or nil
    local key = identity(source.id, manga.id, chapter.id)
    for _, item in ipairs(self.items) do
        if item.key == key then
            -- An explicit download keeps a chapter that was queued for reading online.
            if not temporary and item.temporary then item.temporary = nil; self:_save() end
            if item.status == "failed" or item.status == "cancelled" then
                self:retry(item.id)
            elseif item.status == "done" and (not item.path or lfs.attributes(item.path, "mode") ~= "file") then
                item.status, item.path, item.message = "queued", nil, "Archive missing; downloading again"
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
        status = "queued", done = 0, total = 0, message = "Waiting", error = nil,
        temporary = temporary,
    }
    self.items[#self.items + 1] = item
    self:_save()
    self:_schedule()
    return item, true
end

function Queue:enqueueNextUnread(source, manga, chapters, entry, count)
    local pending = {}
    for _, item in ipairs(self.items) do
        if item.kind ~= "volume" and item.chapter and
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
            if item.kind == "volume" then
                for _, member in ipairs(item.members or {}) do
                    local entry = self.library[item.source_id .. ":" .. tostring(item.manga.id)]
                    local record = entry and entry.downloads and entry.downloads[tostring(member.id)]
                    local available = record and record.path
                        and lfs.attributes(record.path, "mode") == "file"
                    local key = identity(item.source_id, item.manga.id, member.id)
                    local found = false
                    for _, dependency in ipairs(self.items) do
                        if dependency.key == key then
                            found = true
                            if not available and (dependency.status == "failed" or dependency.status == "cancelled"
                                or (dependency.status == "done"
                                    and (not dependency.path or lfs.attributes(dependency.path, "mode") ~= "file"))) then
                                dependency.status, dependency.error, dependency.path = "queued", nil, nil
                                dependency.message = "Retrying for volume"
                            end
                        end
                    end
                    if not found and not available then
                        local source = self.sources[item.source_id]
                        if source then self:enqueue(source, item.manga, member) end
                    end
                end
            end
            item.status, item.error, item.message = "queued", nil, "Waiting to resume"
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
            item.status, item.message = "cancelled", "Cancelled; completed pages kept for retry"
            if self.worker and self.worker.item == item then
                ffiutil.terminateSubProcess(self.worker.pid)
                self.worker.terminated = true
            end
            self:_save()
            self:_schedule()
            return true
        end
    end
    return false
end

-- Pause keeps queued jobs; the running chapter stops and resumes later from
-- its verified page files.
function Queue:pause()
    self.paused = true
    self.settings:saveSetting("download_paused", true)
    if self.worker then
        local item = self.worker.item
        if item.status == "downloading" or item.status == "building" then
            item.status, item.message = "queued", "Paused"
        end
        ffiutil.terminateSubProcess(self.worker.pid)
        self.worker.terminated = true
    end
    self:_save()
    self:_schedule()
end
function Queue:resume()
    self.paused = false
    self.settings:saveSetting("download_paused", false)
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
            item.status, item.message = "cancelled", "Cancelled"
            n = n + 1
        end
    end
    if self.worker then
        ffiutil.terminateSubProcess(self.worker.pid)
        self.worker.terminated = true
    end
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
    if self.worker then
        local item = self.worker.item
        if item.status == "downloading" then
            item.status, item.message = "queued", "Paused for KOReader exit; will resume"
            self:_save()
        end
        ffiutil.terminateSubProcess(self.worker.pid)
        self.worker.terminated = true
        self:_schedule() -- collect child if UIManager remains alive briefly
    end
end

function Queue:_schedule()
    if (not self.started and not self.worker) or self.tick_scheduled then return end
    local pending = self.worker ~= nil
    if not pending then
        for _, item in ipairs(self.items) do
            if item.status == "queued" then pending = true; break end
        end
    end
    if not pending then return end -- no idle timer / wakeups
    self.tick_scheduled = true
    UIManager:scheduleIn(self.worker and Queue.POLL_SECONDS or 0, function()
        self.tick_scheduled = false
        if self.worker then self:_poll() else self:_next() end
    end)
end

function Queue:_next()
    if self.worker or self.paused then return end
    -- Offline: wait (the app restarts the queue when Wi-Fi connects).
    if self.is_online and not self.is_online() then
        self.waiting_network = true
        return
    end
    self.waiting_network = false
    for _, item in ipairs(self.items) do
        if item.status == "queued" then
            if item.kind == "volume" then
                local entry = self.library[item.source_id .. ":" .. tostring(item.manga.id)]
                local downloads = entry and entry.downloads or {}
                local missing
                for _, member in ipairs(item.members or {}) do
                    local record = downloads and downloads[tostring(member.id)]
                    if not (record and record.path and lfs.attributes(record.path, "mode") == "file") then
                        missing = member
                        break
                    end
                end
                if missing then
                    item.status = "failed"
                    item.error = "Chapter " .. compact(missing.title or missing.number or missing.id)
                        .. " is missing. Retry this volume to resume its download."
                    item.message = item.error
                    self:_save()
                else
                    self:_spawnVolume(item, entry)
                    return
                end
            else
            local source = self.sources[item.source_id]
            if not source or type(source.pages) ~= "function" then
                item.status, item.error = "failed", "Source adapter is unavailable"
                item.message = item.error
                self:_save()
            else
                self:_spawn(item, source)
                return
            end
            end
        end
    end
end

function Queue:_spawnVolume(item, entry)
    local stamp = tostring(os.time()) .. "-" .. item.id
    local base = (self.settings.file or "/tmp/mangalibrary") .. ".queue-" .. stamp
    local progress_path, result_path = base .. ".progress", base .. ".result"
    local selected = {}
    for _, member in ipairs(item.members) do
        local record = entry.downloads[tostring(member.id)]
        selected[#selected + 1] = { path = record.path,
            label = member.title or record.title or tostring(member.number or member.id) }
    end
    local pid, err = ffiutil.runInSubProcess(function()
        local ok, result = pcall(Volume.build, selected, {
            progress = function(done, total, name)
                atomic(progress_path, tostring(done) .. "\t" .. tostring(total)
                    .. "\nPacking " .. compact(name))
                return true
            end,
        })
        pcall(atomic, result_path, (ok and "OK\n" .. result.path or "ERR\n" .. tostring(result)))
    end)
    if not pid then
        item.status, item.error = "failed", "Could not start volume worker: " .. compact(err)
        item.message = item.error
        self:_save()
        self:_schedule()
        return
    end
    item.status, item.done, item.total = "downloading", 0, 0
    item.message, item.error = "Building volume", nil
    self.worker = { item = item, pid = pid, progress = progress_path,
        result = result_path, started = os.time(), last_progress = nil,
        source_paths = selected }
    UIManager:preventStandby()
    self:_save()
    self:_schedule()
end

function Queue:_spawn(item, source)
    local stamp = tostring(os.time()) .. "-" .. item.id
    local base = (self.settings.file or "/tmp/mangalibrary") .. ".queue-" .. stamp
    local progress_path, result_path = base .. ".progress", base .. ".result"
    local root = self.root()
    local download, http_factory = self.download, self.http_factory
    local pid, err = ffiutil.runInSubProcess(function()
        local ok, result = pcall(function()
            local http = http_factory() -- never use the UI's modal HTTP executor in a child
            local pages = source:pages(http, item.chapter)
            return download.run(http, item.source_id, item.manga, item.chapter, pages, root,
                function(done, total, message)
                    atomic(progress_path, tostring(done) .. "\t" .. tostring(total) .. "\n" .. compact(message))
                    return true
                end)
        end)
        local prefix = ok and "OK\n" or "ERR\n"
        pcall(atomic, result_path, prefix .. tostring(result))
    end)
    if not pid then
        item.status, item.error = "failed", "Could not start download worker: " .. compact(err)
        item.message = item.error
        self:_save()
        self:_schedule()
        return
    end
    item.status, item.done, item.total = "downloading", 0, 0
    item.message, item.error = "Starting", nil
    self.worker = { item = item, pid = pid, progress = progress_path,
        result = result_path, started = os.time(), last_progress = nil }
    UIManager:preventStandby()
    self:_save()
    self:_schedule()
end

function Queue:_poll()
    local worker = self.worker
    if not worker then return self:_schedule() end
    local item = worker.item
    local progress = read_file(worker.progress)
    if progress and progress ~= worker.last_progress and item.status == "downloading" then
        worker.last_progress = progress
        local done, total, message = progress:match("^(%d+)\t(%d+)\n(.*)$")
        if done then
            item.done, item.total, item.message = tonumber(done), tonumber(total), message
            self:_save() -- one checkpoint per page/state change
        end
    end
    if os.time() - worker.started > Queue.MAX_SECONDS and not worker.terminated then
        ffiutil.terminateSubProcess(worker.pid)
        worker.terminated = true
        item.status, item.error = "failed", "Download reached its 32-minute time limit"
        item.message = item.error
        self:_save()
    end
    if not ffiutil.isSubProcessDone(worker.pid) then
        return self:_schedule()
    end
    local result = read_file(worker.result)
    if item.status == "downloading" then
        if result and result:sub(1, 3) == "OK\n" then
            local path = result:sub(4)
            if lfs.attributes(path, "mode") == "file" then
                local key = item.source_id .. ":" .. tostring(item.manga.id)
                local entry = self.library[key] or { source = item.source_id, manga = item.manga, downloads = {} }
                entry.downloads = entry.downloads or {}
                if item.kind == "volume" then
                    for _, member in ipairs(item.members) do
                        local record = entry.downloads[tostring(member.id)] or {}
                        record.path, record.volume_member = path,
                            member.title or record.title or tostring(member.number or member.id)
                        record.title = record.title or member.title
                        record.number = record.number or member.number
                        entry.downloads[tostring(member.id)] = record
                        local chapter_key = identity(item.source_id, item.manga.id, member.id)
                        for _, previous in ipairs(self.items) do
                            if previous.key == chapter_key and previous.status == "done" then
                                previous.path, previous.message = path, "In volume"
                            end
                        end
                    end
                else
                    entry.downloads[tostring(item.chapter.id)] = {
                        path = path, title = item.chapter.title, number = item.chapter.number,
                        temporary = item.temporary,
                        expires = item.temporary and (os.time() + Queue.TEMPORARY_SECONDS) or nil,
                    }
                end
                self.library[key] = entry
                if self.on_entry then self.on_entry(entry) end
                item.status, item.path = "done", path
                item.message = item.kind == "volume" and "Volume ready; import manga on Kobo"
                    or (item.temporary and "Read online; removed after a day" or "Downloaded")
                if item.kind == "volume" then
                    -- Persist the new library map before pruning temporary
                    -- chapter files. Existing Nickel books are never removed.
                    self:_save()
                    for _, selected in ipairs(worker.source_paths or {}) do
                        if selected.path ~= path then
                            local status = LibraryFile.nickelStatus(selected.path)
                            if status and status.indexed == false then os.remove(selected.path) end
                        end
                    end
                end
            else
                item.status, item.error = "failed", "Archive was not found after download"
                item.message = item.error
            end
        else
            item.status, item.error = "failed", compact(result and result:sub(5) or "Worker stopped without a result")
            if item.kind == "volume" then
                item.error = item.error .. " Chapter files were kept; retry this volume."
            end
            item.message = item.error
        end
    end
    os.remove(worker.progress)
    os.remove(worker.progress .. ".part")
    os.remove(worker.result)
    os.remove(worker.result .. ".part")
    self.worker = nil
    UIManager:allowStandby()
    self:_save()
    self:_schedule()
end

return Queue
