-- Small asynchronous cover cache for the native grid. One worker fetches at
-- most one visible page (nine images) and writes each file atomically.
--
-- Covers of library manga live in <dir>/keep, which pruning never touches,
-- so the library shows its covers offline. When idle after a page, the
-- cache fetches the remaining library covers in the background (see
-- Cache.backfill). A manga whose cover cannot be fetched (offline, dead
-- host, a Mihon local cover) gets a thumbnail of the first page of a
-- downloaded chapter, stored under its `cover_alt` key.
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
Cache.MAX_CACHE_BYTES = 40 * 1024 * 1024   -- Browse covers; library covers are in keep/
Cache.MAX_SECONDS = 150
Cache.FAIL_SECONDS = 30 * 60   -- don't retry a failed cover for this long
Cache.THUMB_W = 360            -- width of thumbnails made from chapter pages
Cache.KEEP_W = 450             -- library covers wider than this are shrunk (grid cards are ~230 px)
Cache.KEEP_SHRINK_BYTES = 80 * 1024
Cache.color = false            -- app pref "color_covers": keep colour in shrunk covers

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
        -- Leftovers of killed downloads.
        if name:match("%.part$") or name:match("%.small$") or name:match("%.failed$") then
            local attr = lfs.attributes(dir .. "/" .. name)
            if attr and os.time() - (attr.modification or 0) > 3600 then os.remove(dir .. "/" .. name) end
        end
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

-- Thumbnail of a chapter's first page (any CBZ: ours are stored, other
-- apps' are deflated). Tiny first images are usually scanlator logos, so
-- the first page of at least 20 KB wins. Runs in the worker child.
function Cache.thumbFromCbz(cbz, out)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    assert(reader:open(cbz), "chapter archive did not open")
    local pages = {}
    for entry in reader:iterate() do
        if entry.mode == "file" and entry.path:lower():match("%.[a-z]+$")
            and ({ [".jpg"] = 1, [".jpeg"] = 1, [".png"] = 1, [".webp"] = 1, [".gif"] = 1 })[entry.path:lower():match("%.[a-z]+$")]
            and entry.size > 0 and entry.size <= 16 * 1024 * 1024 then
            pages[#pages + 1] = entry
        end
    end
    table.sort(pages, function(a, b) return a.path < b.path end)
    local pick = pages[1]
    for i = 1, math.min(#pages, 4) do
        if pages[i].size >= 20 * 1024 then pick = pages[i]; break end
    end
    local data = pick and reader:extractToMemory(pick.path)
    reader:close()
    assert(data and #data > 0, "no image in chapter")
    Cache.writeThumb(data, out, Cache.THUMB_W)
end

-- Decode image bytes, scale to at most max_w wide and write a JPEG to out.
function Cache.writeThumb(data, out, max_w)
    local RenderImage = require("ui/renderimage")
    local bb = assert(RenderImage:renderImageData(data, #data, false), "image did not decode")
    local w, h = bb:getWidth(), bb:getHeight()
    if w > max_w then
        local small = bb:scale(max_w, math.max(1, math.floor(h * max_w / w)))
        bb:free()
        bb = small
    end
    -- Grayscale screens: a gray JPEG is smaller and looks the same.
    local part = out .. ".part"
    local ok_dev, Device = pcall(require, "device")
    local gray = not Cache.color
        or (ok_dev and Device and Device.hasColorScreen and not Device:hasColorScreen())
    local ok, err
    if gray then
        local ffi = require("ffi")
        local Jpeg = require("ffi/jpeg")
        local dump, n = bb:getBufferData()
        ok, err = pcall(Jpeg.encodeToFile, part, ffi.cast("uint8_t*", dump.data), dump.w, dump.h, n, 75,
            dump.stride, ffi.C.TJSAMP_GRAY)
        if ok and err == false then ok = false end
        if dump ~= bb then dump:free() end
    end
    if not ok then ok, err = bb:writeToFile(part, "jpg", 80) end
    bb:free()
    assert(ok, err)
    image_type(part)
    assert(os.rename(part, out))
end

-- Library covers are kept for good, so big ones are shrunk to KEEP_W.
-- Best effort: on any failure the original stays.
function Cache.shrinkKept(path, prefix)
    local attr = lfs.attributes(path)
    if not attr or attr.size <= Cache.KEEP_SHRINK_BYTES then return path end
    local file = io.open(path, "rb")
    if not file then return path end
    local data = file:read("*a")
    file:close()
    local out = prefix .. ".jpg"
    local tmp = prefix .. ".small"
    local ok = pcall(Cache.writeThumb, data, tmp, Cache.KEEP_W)
    local new = ok and lfs.attributes(tmp)
    if not new or new.size >= attr.size then os.remove(tmp); return path end
    if not os.rename(tmp, out) then os.remove(tmp); return path end
    if path ~= out then os.remove(path) end
    return out
end

function Cache.new(dir, on_update, client_factory)
    mkdirs(dir)
    mkdirs(dir .. "/keep")
    return setmetatable({ dir = dir, keep_dir = dir .. "/keep", on_update = on_update,
        client_factory = client_factory, worker = nil, pending = nil, failed = {} }, Cache)
end

local function find(prefix)
    for _, suffix in ipairs({ "jpg", "png", "webp", "gif" }) do
        local path = prefix .. "." .. suffix
        if lfs.attributes(path, "mode") == "file" then return path end
    end
end

-- url: the cover URL; alt: a stable id of the manga for the thumbnail made
-- from a downloaded chapter (used only when the real cover is missing).
function Cache:realPath(url)
    if type(url) ~= "string" or not url:match("^https?://") then return nil end
    local k = key(url)
    return find(self.keep_dir .. "/" .. k) or find(self.dir .. "/" .. k)
end

function Cache:altPath(alt)
    return type(alt) == "string" and find(self.keep_dir .. "/" .. key(alt)) or nil
end

function Cache:path(url, alt)
    return self:realPath(url) or self:altPath(alt)
end

function Cache:_failed(id)
    local t = id and self.failed[id]
    return t ~= nil and os.time() - t < Cache.FAIL_SECONDS
end

-- Move a cached cover into keep/ so pruning leaves it alone.
function Cache:_pin(path)
    local base = path:sub(#self.dir + 2)
    if path:sub(1, #self.dir + 1) ~= self.dir .. "/" or base:find("/") then return path end
    local target = self.keep_dir .. "/" .. base
    if os.rename(path, target) then return target end
    return path
end

-- Whether an item still needs work the cache could do now.
-- The real cover is still tried while a chapter thumbnail stands in for it.
function Cache:wants(item)
    if self:realPath(item.cover_url) then return false end
    local url = type(item.cover_url) == "string" and item.cover_url:match("^https?://") and item.cover_url
    if url and not self:_failed(url) then return true end
    return item.cover_cbz ~= nil and item.cover_alt ~= nil and not self:altPath(item.cover_alt)
        and not self:_failed("cbz:" .. item.cover_cbz)
end

-- Start a background batch from self.backfill (set by the app: returns the
-- library items still missing a cover). Only when nothing else runs.
function Cache:_backfill()
    if self.worker or not self.backfill then return end
    -- Each child is a fork of KOReader; with a sync or a download running
    -- too, a 256 MB Kobo runs out of memory (and the kernel then kills
    -- random processes). Try again once the other work is done.
    if self.busy and self.busy() then
        if not self.backfill_retry then
            self.backfill_retry = function() self.backfill_retry = nil; self:_backfill() end
            UIManager:scheduleIn(30, self.backfill_retry)
        end
        return
    end
    local ok, items = pcall(self.backfill, Cache.MAX_IMAGES)
    if ok and type(items) == "table" and #items > 0 then self:start(items, true) end
end

function Cache:_poll()
    local worker = self.worker
    if not worker then return end
    local changed = false
    for _, item in ipairs(worker.items) do
        local path = self:path(item.cover_url, item.cover_alt)
        if path and path ~= item.cover_path then
            item.cover_path = path; changed = true; worker.saved = worker.saved + 1
        end
    end
    -- Background batches fetch covers that are not on screen: no repaint.
    if changed and self.on_update and not worker.background then self.on_update() end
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
        local now = os.time()
        -- Only covers the child tried and could not get count as failed;
        -- the rest of a stopped or timed-out batch is simply tried again.
        for _, item in ipairs(worker.items) do
            local mark = item.cover_fail_mark
            local f = mark and io.open(mark, "r")
            if f then
                local kind = f:read("*a"); f:close()
                os.remove(mark)
                -- Network trouble: a 2-minute window instead of the full one.
                local t = kind == "net" and now - math.max(0, Cache.FAIL_SECONDS - 120) or now
                if type(item.cover_url) == "string" and not self:realPath(item.cover_url) then
                    self.failed[item.cover_url] = t
                end
                if item.cover_cbz and not item.cover_path then self.failed["cbz:" .. item.cover_cbz] = t end
            end
        end
        if self.pending then
            local next_items = self.pending
            self.pending = nil
            self:start(next_items)
        elseif worker.saved > 0 and not worker.killed then
            -- Something arrived, so the network works: keep filling the library.
            self:_backfill()
        end
    else
        UIManager:scheduleIn(0.5, worker.poll)
    end
end

function Cache:start(items, background)
    -- Calls may arrive while a previous page's worker is still running.
    -- Stop work for the page no longer visible and retain only the newest
    -- request. The poller reaps the old child before starting its successor.
    if self.worker then
        if background then return true end
        self.pending = items
        self.worker.killed = true
        for _, pid in ipairs(self.worker.pids) do ffiutil.terminateSubProcess(pid) end
        return true
    end
    local visible, missing = {}, {}
    for i = 1, math.min(#items, Cache.MAX_IMAGES) do
        local item = items[i]
        local path = self:path(item.cover_url, item.cover_alt)
        if path and item.cover_keep then path = self:_pin(path) end
        item.cover_path = path
        if self:wants(item) then
            local url = type(item.cover_url) == "string" and item.cover_url:match("^https?://")
                and not self:_failed(item.cover_url) and item.cover_url or nil
            visible[#visible + 1] = item
            local prefix = url and ((item.cover_keep and self.keep_dir or self.dir) .. "/" .. key(url))
            -- The child leaves this marker when the cover really failed.
            item.cover_fail_mark = (prefix or (item.cover_alt and self.keep_dir .. "/" .. key(item.cover_alt))
                or (self.dir .. "/none")) .. ".failed"
            missing[#missing + 1] = { url = url, fail_mark = item.cover_fail_mark,
                headers = item.cover_headers,
                prefix = url and ((item.cover_keep and self.keep_dir or self.dir) .. "/" .. key(url)),
                keep = item.cover_keep,
                cbz = item.cover_alt and not self:altPath(item.cover_alt) and item.cover_cbz or nil,
                alt_prefix = item.cover_alt and (self.keep_dir .. "/" .. key(item.cover_alt)) }
        end
    end
    -- Everything is cached already: the screen drew it, nothing to repaint.
    -- Use the idle worker for the rest of the library.
    if #missing == 0 then
        if not background then self:_backfill() end
        return true
    end
    -- Two downloaders side by side: covers are small, so the time goes into
    -- connection setup and server latency, which overlap well.
    -- One child while other background work runs (memory), else two.
    local children = (background or (self.busy and self.busy())) and 1 or 2
    local shares = {}
    for n = 1, children do shares[n] = {} end
    for i, cover in ipairs(missing) do table.insert(shares[(i - 1) % children + 1], cover) end
    local function download_share(list)
        local http = self.client_factory and self.client_factory() or HTTP.new()
        local started = os.time()
        for index, cover in ipairs(list) do
            if os.time() - started >= Cache.MAX_SECONDS then break end
            local ok, err = false, "no cover URL"
            local url_err
            if cover.url then
                local part = cover.prefix .. ".part"
                ok, err = pcall(function()
                    -- Plain http only for user-configured servers (Suwayomi) whose
                    -- cover URLs carry the server's auth headers.
                    http:download(cover.url, part, cover.headers, Cache.MAX_IMAGE_BYTES * 3, nil,
                        { allow_http = cover.url:match("^http://") ~= nil })
                    local ext = image_type(part)
                    local final = cover.prefix .. "." .. ext
                    assert(os.rename(part, final))
                    if cover.keep then Cache.shrinkKept(final, cover.prefix) end
                end)
                if not ok then os.remove(part); url_err = err end
            end
            if not ok and cover.cbz then
                local cbz_ok, cbz_err = pcall(Cache.thumbFromCbz, cover.cbz, cover.alt_prefix .. ".jpg")
                if cbz_ok then ok = true
                else
                    os.remove(cover.alt_prefix .. ".jpg.part")
                    err = tostring(err) .. "; chapter page: " .. tostring(cbz_err)
                end
            end
            if url_err or not ok then
                -- Tried and failed (even if a chapter page stands in for it).
                -- A dead network is not the cover's fault: retried sooner.
                local e = tostring(url_err or err)
                local mark = io.open(cover.fail_mark, "w")
                if mark then
                    mark:write((e:find("Wi%-Fi") or e:find("timeout") or e:find("[Tt]imed out")) and "net" or "bad")
                    mark:close()
                end
            end
            if not ok then
                io.stdout:write(string.format("[manga covers %d/%d] skipped: %s\n",
                    index, #missing, tostring(err):sub(1, 140)))
            elseif index == #missing or index % 20 == 0 then -- keep crash.log short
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
    local worker = { pids = pids, items = visible, started = os.time(),
        background = background, saved = 0 }
    worker.poll = function() self:_poll() end
    self.worker = worker
    UIManager:preventStandby()
    UIManager:scheduleIn(0.5, worker.poll)
    return true
end

function Cache:stop()
    self.pending = nil
    if self.backfill_retry then UIManager:unschedule(self.backfill_retry); self.backfill_retry = nil end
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
-- Library covers of manga that left the library: keep/ only holds the
-- covers `wanted` lists (urls and "entry:" ids). Returns files removed.
Cache.key = function(id) return key(id) end -- file name (without extension) for a cover id

function Cache:pruneKept(wanted)
    local names = {}
    for _, id in ipairs(wanted) do
        if type(id) == "string" then names[key(id)] = true end
    end
    local removed = 0
    for name in lfs.dir(self.keep_dir) do
        local base = name:match("^([0-9a-f]+)%.[a-z]+$")
        if base and not names[base] and os.remove(self.keep_dir .. "/" .. name) then removed = removed + 1 end
    end
    return removed
end

return Cache
