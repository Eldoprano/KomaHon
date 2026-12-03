-- Read a chapter while it downloads ("read online").
--
-- KOReader opens whole files, so the reader gets a preview CBZ: the pages
-- downloaded so far plus a "still downloading" placeholder for each page
-- still to come (the page count stays right, so the page counter and
-- "last page = read" work). When the reader turns onto a placeholder whose
-- page has arrived, the preview is rebuilt and reopened at that page; when
-- the download finishes, the reader moves to the real CBZ at the next page
-- turn. The preview lives in KOReader's cache and is removed afterwards.
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Download = dofile(HERE .. "download.lua")
local Zip = dofile(HERE .. "zip.lua")

local gettime = require("socket").gettime

local Stream = {}
Stream.FIRST_PAGES = 2       -- open once this many pages are in
Stream.MAX_PAGE_BYTES = 32 * 1024 * 1024

local function cache_dir()
    local dir = DataStorage:getDataDir() .. "/cache/mangalibrary-stream"
    if lfs.attributes(dir, "mode") ~= "directory" then
        lfs.mkdir(DataStorage:getDataDir() .. "/cache")
        lfs.mkdir(dir)
    end
    return dir
end

-- A white page that says the real one is on its way.
function Stream.placeholder()
    local path = cache_dir() .. "/placeholder-v1.jpg"
    if lfs.attributes(path, "mode") == "file" then return path end
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local w, h = 600, 850
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    local box = TextBoxWidget:new{
        text = "This page is still downloading.\n\nIt shows up by itself once it is here.",
        face = Font:getFace("cfont", 24), width = w - 80, alignment = "center",
    }
    box:paintTo(bb, 40, math.floor(h / 2 - box:getSize().h / 2))
    box:free()
    local ok, err = bb:writeToFile(path .. ".part", "jpg", 85)
    bb:free()
    assert(ok ~= false, err)
    assert(os.rename(path .. ".part", path))
    return path
end

function Stream:isReady(i)
    local page = self.working .. "/" .. string.format("%04d", i)
    return lfs.attributes(page .. ".ok", "mode") == "file" and lfs.attributes(page, "mode") == "file"
end

-- Ask the download for this page next (download.lua reads .want).
function Stream:want(page)
    local path = self.working .. "/.want"
    local f = io.open(path .. ".part", "w")
    if not f then return end
    f:write(tostring(page), "\n")
    f:close()
    os.rename(path .. ".part", path)
end

-- Is there a page on disk that the preview shows as a placeholder?
function Stream:hasNew()
    for i = 1, self.total do
        if not self:shows(i) and self:isReady(i) then return true end
    end
    return false
end

-- The pages the reader opens at are in: the start page and the next one.
function Stream.canOpen(app, entry, chapter, job, start)
    local stream = Stream.new(app, entry, chapter, job)
    start = math.max(1, math.min(tonumber(start) or 1, math.max(stream.total, 1)))
    return stream:isReady(start) and (start >= stream.total or stream:isReady(start + 1))
end

function Stream.ready(job)
    local total, done = tonumber(job.total) or 0, tonumber(job.done) or 0
    return job.status == "downloading" and total > 0 and done < total
        and done >= math.min(Stream.FIRST_PAGES, total)
end

function Stream.new(app, entry, chapter, job)
    local final, _, working = Download.paths(app:downloadDir(), job.source_id, job.manga, job.chapter)
    local key = app:entryKey(entry)
    local name = string.format("%08x%08x", Zip.crc32(key .. "\n" .. tostring(chapter.id)),
        Zip.crc32(tostring(chapter.id) .. key))
    return setmetatable({
        app = app, key = key, chapter_id = tostring(chapter.id), job_id = job.id,
        total = tonumber(job.total) or 0, final = final, working = working,
        path = cache_dir() .. "/" .. name .. ".cbz", built = 0,
    }, { __index = Stream })
end

-- Put every page that has arrived into the preview (the download can jump
-- ahead to a page the reader asked for). The first call writes the file
-- with a placeholder for each missing page; later ones add the new pages to
-- it (Zip.append) instead of writing everything again. `n` is ignored; kept
-- for callers that still pass a count.
function Stream:build(n)
    local started = gettime()
    local fresh = self.zip == nil
    local built = fresh and {} or self.built_set
    local changes, added, placeholder = {}, 0, nil
    for i = 1, self.total do
        if not built[i] then
            local page = self.working .. "/" .. string.format("%04d", i)
            if self:isReady(i) then
                local ext = Download.image_type(page, Stream.MAX_PAGE_BYTES)
                changes[i] = { path = page, name = string.format("%04d.%s", i, ext), max_bytes = Stream.MAX_PAGE_BYTES }
                added = added + 1
            elseif fresh then
                placeholder = placeholder or Stream.placeholder()
                changes[i] = { path = placeholder, name = string.format("%04d.jpg", i) }
            end
        end
    end
    if fresh then
        self.mtime = self.mtime or lfs.attributes(self.path, "modification")
        self.zip = Zip.append(self.path .. ".part", nil, changes)
        assert(os.rename(self.path .. ".part", self.path))
    elseif added > 0 then
        local ok, zip = pcall(Zip.append, self.path, self.zip, changes)
        if not ok then
            -- The file may be cut off: write it whole next time.
            self.zip, self.built_set, self.built = nil, nil, 0
            error(zip, 0)
        end
        self.zip = zip
    end
    -- KOReader keeps drawn pages by file and modification time (whole
    -- seconds): a preview written twice within a second would show the
    -- placeholder it drew before. Every version gets a time of its own.
    if fresh or added > 0 then
        local mtime = lfs.attributes(self.path, "modification")
        if mtime and self.mtime and mtime <= self.mtime then
            mtime = self.mtime + 1
            lfs.touch(self.path, mtime, mtime)
        end
        self.mtime = mtime
    end
    local count = 0
    for i, change in pairs(changes) do
        if change.path ~= placeholder then built[i] = true end
    end
    for _ in pairs(built) do count = count + 1 end
    self.built, self.built_set = count, built
    logger.info(string.format("mangalibrary stream: preview has %d of %d pages (%d new, %d ms)",
        count, self.total, added, math.floor((gettime() - started) * 1000)))
end

-- Open the chapter from what has arrived so far. Returns true when it did.
function Stream.open(app, entry, chapter, job)
    local stream = Stream.new(app, entry, chapter, job)
    local ok, err = pcall(function()
        stream:build()
    end)
    if not ok then
        logger.warn("mangalibrary stream: could not start:", err)
        return false
    end
    local Reading = dofile(HERE .. "reading.lua")
    Reading.open(app, entry, chapter, { path = stream.path, stream = stream })
    return true
end

local function current_page(ui)
    return ui and ui.paging and ui.paging.current_page
end

-- Reopen the preview (or the finished CBZ) at `page`.
function Stream:reopen(ui, page, path)
    local app = self.app
    local reading = app.reading
    if not reading or reading.stream ~= self or self.reopening then return end
    self.reopening = true
    -- Never close the document inside the event that asked for it (a page
    -- turn is still being handled by other reader modules).
    UIManager:nextTick(function() self:_reopen(ui, page, path) end)
end

function Stream:_reopen(ui, page, path)
    local app = self.app
    local reading = app.reading
    if not reading or reading.stream ~= self or not ui.document then self.reopening = false; return end
    -- The page browser draws from the document about to be replaced.
    if reading.page_browser then pcall(reading.page_browser.onClose, reading.page_browser) end
    reading.ready = false
    local Reading = dofile(HERE .. "reading.lua")
    local started = gettime()
    local function after(new_ui)
        self.reopening = false
        Reading.configure(app, new_ui, page)
        local follow = self.after_reopen
        self.after_reopen = nil
        if follow then pcall(follow, new_ui) end
        logger.info(string.format("mangalibrary stream: reopened at page %s in %d ms", tostring(page),
            math.floor((gettime() - started) * 1000)))
    end
    if path and path ~= reading.path then
        -- The download is complete: read the real file from now on.
        local preview = reading.path
        reading.path, reading.stream = path, nil
        ui:switchDocument(path, true, after)
        UIManager:scheduleIn(2, function() Stream.removePreview(preview) end)
    else
        reading.reloading = true
        ui:reloadDocument(nil, true, function(new_ui)
            reading.reloading = false
            after(new_ui)
        end)
    end
end

function Stream:shows(page)
    return self.built_set and self.built_set[page] or false
end

-- The reader turned to `page`.
function Stream:onPage(ui, page)
    if self.reopening then return end
    -- The download follows the reader: this page, the next, the one before.
    if page ~= self.wanted_page and not self.final_ready then
        self.wanted_page = page
        self:want(page)
    end
    -- A page the preview has is shown as it is: reopening takes seconds on
    -- an e-reader, so it happens only for a page that is missing.
    if self:shows(page) then return end
    if self.final_ready then
        return self:reopen(ui, page, self.final_ready)
    end
    if self:isReady(page) then
        local ok, err = pcall(self.build, self)
        if ok then return self:reopen(ui, page) end
        logger.warn("mangalibrary stream: rebuild failed:", err)
    end
    -- Not here yet: fetch it next instead of after every page before it.
    self.waiting = page
    self:want(page)
end

-- Queue progress for the streamed chapter.
function Stream:onJob(ui, job)
    if self.reopening then return end
    if job.status == "done" and job.path and lfs.attributes(job.path, "mode") == "file" then
        self.final_ready = job.path
        -- Waiting on a placeholder: go now. Otherwise at the next page turn.
        local page = current_page(ui)
        if self.waiting or (page and not self:shows(page)) then
            self.waiting = nil
            self:reopen(ui, page, job.path)
        end
        return
    end
    if job.status == "failed" or job.status == "cancelled" then
        if not self.failed_told then
            self.failed_told = true
            self.app:toast("Download stopped: " .. tostring(job.error or job.message or job.status))
        end
        return
    end
    if self.waiting and self:isReady(self.waiting) then
        local page = self.waiting
        self.waiting = nil
        local ok, err = pcall(self.build, self)
        if ok then self:reopen(ui, page) else logger.warn("mangalibrary stream: rebuild failed:", err) end
    end
end

function Stream.removePreview(path)
    if type(path) ~= "string" or not path:find("/mangalibrary-stream/", 1, true) then return end
    os.remove(path)
    os.remove(path .. ".part")
    pcall(function() require("readhistory"):removeItemByPath(path) end)
    local sdr = path:gsub("%.cbz$", ".sdr")
    if lfs.attributes(sdr, "mode") == "directory" then
        pcall(function() require("ffi/util").purgeDir(sdr) end)
    end
end

return Stream
