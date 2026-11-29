-- Small asynchronous cover cache for the native grid. One worker fetches at
-- most one visible page (nine images) and writes each file atomically.
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local HTTP = dofile(HERE .. "http.lua")
local Zip = dofile(HERE .. "zip.lua")

local Cache = {}
Cache.__index = Cache
Cache.MAX_IMAGES = 30
Cache.MAX_IMAGE_BYTES = 1024 * 1024
Cache.MAX_CACHE_BYTES = 120 * 1024 * 1024
Cache.MAX_SECONDS = 150

local function key(url)
    return string.format("%08x%08x", Zip.crc32(url), Zip.crc32(url:reverse()))
end

local function mkdirs(path)
    assert(type(path) == "string" and path ~= "" and not path:find("%z"), "Invalid cover cache path")
    local current = path:sub(1, 1) == "/" and "/" or ""
    for part in path:gmatch("[^/]+") do
        assert(part ~= "..", "Invalid cover cache path")
        if part ~= "." then
            current = current .. ((current == "" or current == "/") and "" or "/") .. part
            local attr = lfs.symlinkattributes(current)
            if attr then
                assert(attr.mode == "directory", "Cover cache path is not a directory")
            else
                assert(lfs.mkdir(current))
            end
        end
    end
end

local function image_type(path)
    local file = assert(io.open(path, "rb"))
    local head = file:read(32) or ""
    local size = file:seek("end")
    if not size or size < 8 or size > Cache.MAX_IMAGE_BYTES * 3 then
        file:close()
        error("Cover exceeds size limit or is empty")
    end
    file:seek("end", -math.min(size, 16))
    local tail = file:read("*a") or ""
    file:close()
    if head:sub(1, 3) == "\255\216\255" and tail:sub(-2) == "\255\217" then return "jpg" end
    if head:sub(1, 8) == "\137PNG\013\010\026\010"
        and tail:sub(-12) == "\000\000\000\000IEND\174\066\096\130" then return "png" end
    if (head:sub(1, 6) == "GIF87a" or head:sub(1, 6) == "GIF89a")
        and tail:sub(-1) == ";" then return "gif" end
    if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then
        local a, b, c, d = head:byte(5, 8)
        if a + b * 256 + c * 65536 + d * 16777216 + 8 == size then return "webp" end
    end
    error("Unsupported or incomplete cover image")
end

local function prune(dir)
    local files, total = {}, 0
    for name in lfs.dir(dir) do
        if name:match("^[0-9a-f]+%.[a-z]+$")
            and (name:match("%.jpg$") or name:match("%.png$")
                or name:match("%.gif$") or name:match("%.webp$")) then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "file" then
                total = total + attr.size
                files[#files + 1] = { path = path, size = attr.size,
                    time = attr.modification or 0 }
            end
        end
    end
    if total <= Cache.MAX_CACHE_BYTES then return end
    table.sort(files, function(a, b) return a.time < b.time end)
    for _, file in ipairs(files) do
        if total <= Cache.MAX_CACHE_BYTES then break end
        if os.remove(file.path) then total = total - file.size end
    end
end

function Cache.new(dir, on_update, client_factory)
    mkdirs(dir)
    return setmetatable({ dir = dir, on_update = on_update,
        client_factory = client_factory, worker = nil, pending = nil }, Cache)
end

function Cache:path(url)
    if type(url) ~= "string" or not url:match("^https?://") then return nil end
    local prefix = self.dir .. "/" .. key(url)
    for _, suffix in ipairs({ "jpg", "png", "webp", "gif" }) do
        local path = prefix .. "." .. suffix
        if lfs.attributes(path, "mode") == "file" then return path end
    end
    return nil
end

function Cache:_poll()
    local worker = self.worker
    if not worker then return end
    local changed = false
    for _, item in ipairs(worker.items) do
        if not item.cover_path then
            local path = self:path(item.cover_url)
            if path then item.cover_path = path; changed = true end
        end
    end
    if changed and self.on_update then self.on_update() end
    -- An update callback may close the grid and stop this worker.
    if self.worker ~= worker then return end
    local done = true
    for _, pid in ipairs(worker.pids) do
        if not ffiutil.isSubProcessDone(pid) then
            if os.time() - worker.started >= Cache.MAX_SECONDS then ffiutil.terminateSubProcess(pid) end
            if not ffiutil.isSubProcessDone(pid) then done = false end
        end
    end
    if done then
        self.worker = nil
        UIManager:allowStandby()
        if self.pending then
            local next_items = self.pending
            self.pending = nil
            self:start(next_items)
        end
    else
        UIManager:scheduleIn(0.5, worker.poll)
    end
end

function Cache:start(items)
    -- Calls may arrive while a previous page's worker is still running.
    -- Stop work for the page no longer visible and retain only the newest
    -- request. The poller reaps the old child before starting its successor.
    if self.worker then
        self.pending = items
        for _, pid in ipairs(self.worker.pids) do ffiutil.terminateSubProcess(pid) end
        return true
    end
    local visible, missing = {}, {}
    for i = 1, math.min(#items, Cache.MAX_IMAGES) do
        local item = items[i]
        if type(item.cover_url) == "string" and item.cover_url:match("^https?://") then
            local path = self:path(item.cover_url)
            if path then item.cover_path = path
            else
                visible[#visible + 1] = item
                missing[#missing + 1] = { url = item.cover_url,
                    headers = item.cover_headers,
                    prefix = self.dir .. "/" .. key(item.cover_url) }
            end
        end
    end
    -- Everything is cached already: the screen drew it, nothing to repaint.
    if #missing == 0 then return true end
    -- Two downloaders side by side: covers are small, so the time goes into
    -- connection setup and server latency, which overlap well.
    local shares = { {}, {} }
    for i, cover in ipairs(missing) do table.insert(shares[(i - 1) % 2 + 1], cover) end
    local function download_share(list)
        local http = self.client_factory and self.client_factory() or HTTP.new()
        local started = os.time()
        for index, cover in ipairs(list) do
            if os.time() - started >= Cache.MAX_SECONDS then break end
            local part = cover.prefix .. ".part"
            local ok, err = pcall(function()
                -- Plain http only for user-configured servers (Suwayomi) whose
                -- cover URLs carry the server's auth headers.
                http:download(cover.url, part, cover.headers, Cache.MAX_IMAGE_BYTES * 3, nil,
                    { allow_http = cover.url:match("^http://") ~= nil })
                local ext = image_type(part)
                assert(os.rename(part, cover.prefix .. "." .. ext))
            end)
            if not ok then
                os.remove(part)
                io.stdout:write(string.format("[manga covers %d/%d] skipped: %s\n",
                    index, #missing, tostring(err):sub(1, 140)))
            else
                io.stdout:write(string.format("[manga covers %d/%d] saved\n",
                    index, #missing))
            end
            io.stdout:flush()
        end
    end
    local pids = {}
    for n, list in ipairs(shares) do
        if #list > 0 then
            local pid = ffiutil.runInSubProcess(function()
                download_share(list)
                if n == 1 then prune(self.dir) end
            end)
            if pid then pids[#pids + 1] = pid end
        end
    end
    if #pids == 0 then return false end
    local worker = { pids = pids, items = visible, started = os.time() }
    worker.poll = function() self:_poll() end
    self.worker = worker
    UIManager:preventStandby()
    UIManager:scheduleIn(0.5, worker.poll)
    return true
end

function Cache:stop()
    self.pending = nil
    if self.worker then
        local worker = self.worker
        UIManager:unschedule(worker.poll)
        for _, pid in ipairs(worker.pids) do ffiutil.terminateSubProcess(pid) end
        -- Reap the children asynchronously; never wait on network teardown here.
        local function reap()
            local all = true
            for _, pid in ipairs(worker.pids) do
                if not ffiutil.isSubProcessDone(pid) then all = false end
            end
            if all then
                UIManager:allowStandby()
            else
                UIManager:scheduleIn(0.8, reap)
            end
        end
        self.worker = nil
        UIManager:scheduleIn(0.8, reap)
    end
end

Cache.image_type = image_type
return Cache
