-- Small asynchronous cover cache for the native grid. One worker fetches at
-- most one visible page (nine images) and writes each file atomically.
--
-- Covers of library manga live in <dir>/keep, which pruning never touches,
-- so the library shows its covers offline. When idle after a page, the
-- cache fetches the remaining library covers in the background (see
-- Cache.backfill). A manga whose cover cannot be fetched (offline, dead
-- host, a Mihon local cover) gets a thumbnail of the first page of a
-- downloaded chapter, stored under its `cover_alt` key.
--
-- Covers a Suwayomi server would fetch from a manga site are downloaded
-- from that site instead when the server says where they are (the KomaHon
-- gate does, see Cache.directAddresses); the server's copy is the fallback.
-- Many readers share that server, and every cover it fetches is one more
-- request to the site from its one address.
local ffiutil = require("ffi/util")
local json = require("dkjson")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local HTTP = dofile(HERE .. "http.lua")
local Zip = dofile(HERE .. "zip.lua")
local DirectHosts = dofile(HERE .. "directhosts.lua")
local Memory = dofile(HERE .. "memory.lua")

local Cache = {}
Cache.__index = Cache
Cache.MAX_IMAGES = 30
Cache.MAX_IMAGE_BYTES = 1024 * 1024
Cache.MAX_CACHE_BYTES = 40 * 1024 * 1024   -- Browse covers; library covers are in keep/
Cache.MAX_SECONDS = 150
Cache.BACKFILL_MIN_MB = 56        -- available memory below which the background batches wait
Cache.BACKFILL_REST_SECONDS = 120 -- pause after a background batch that saved nothing
Cache.REQUEST_SECONDS = 40     -- one cover request (the transport's default is 60)
Cache.DIRECT_SECONDS = 20      -- one try at the cover on the source's own site
Cache.NO_DIRECT_SECONDS = 24 * 3600 -- a server without cover addresses is asked again after this
Cache.FAIL_SECONDS = 30 * 60   -- don't retry a failed cover for this long
-- A cover that really failed (not the network) is tried again after these
-- waits, across restarts; after the last one the cover is given up until its
-- address changes or the cover cache is cleared.
Cache.RETRY_WAITS = { 6 * 3600, 24 * 3600, 72 * 3600 }
Cache.THUMB_W = 360            -- width of thumbnails made from chapter pages
Cache.KEEP_W = 450             -- library covers wider than this are shrunk (grid cards are ~230 px)
Cache.KEEP_SHRINK_BYTES = 80 * 1024
Cache.color = false            -- app pref "color_covers": keep colour in shrunk covers

-- File name (without extension) of a cover id. Screens ask for the same ids
-- on every repaint, so the two checksums are remembered.
local key_memo, key_count = {}, 0
local function key(url)
    local k = key_memo[url]
    if k then return k end
    k = string.format("%08x%08x", Zip.crc32(url), Zip.crc32(url:reverse()))
    if key_count >= 4000 then key_memo, key_count = {}, 0 end
    key_memo[url], key_count = k, key_count + 1
    return k
end

-- MangaDex sends browser-like User-Agents (http.lua's default) to a bot
-- challenge page instead of the image, so its covers need an honest client
-- name. Covers saved by
-- Mihon or a Suwayomi server are the original uploads, often several MB:
-- ask for MangaDex's 512 px thumbnail of it first.
Cache.MANGADEX_UA = "KOReader-MangaLibrary/0.2"
-- Returns the URLs to try in order and the headers to send.
function Cache.request(url, headers)
    local host = url:match("^https?://([^/:?#]+)")
    host = host and host:lower() or ""
    if not (host == "mangadex.org" or host:sub(-13) == ".mangadex.org"
        or host:sub(-17) == ".mangadex.network") then
        return { url }, headers
    end
    local h = {}
    for k, v in pairs(headers or {}) do h[k] = v end
    local has_ua = false
    for k in pairs(h) do if k:lower() == "user-agent" then has_ua = true end end
    if not has_ua then h["User-Agent"] = Cache.MANGADEX_UA end
    local urls = { url }
    if host == "uploads.mangadex.org" and url:match("/covers/[^/?#]+/[^/?#]+$")
        and not url:match("%.%d+%.jpg$") then
        urls = { url .. ".512.jpg", url }
    end
    return urls, h
end

-- Where the covers of a Suwayomi server's manga live on the sources' own
-- sites. covers: { { url =, headers = }, ... }; the ones whose url is a
-- server thumbnail (<server>/api/v1/manga/<id>/thumbnail) are asked for with
-- one request per server (GET <server>/komahon/v1/covers?ids=1,2,3, answered
-- by the KomaHon gate). Returns { [cover url] = { url =, headers = } } for
-- those the reader can download itself. A server that does not know the
-- request (a plain Suwayomi) is remembered in `dir` and not asked for a day.
function Cache.directAddresses(http, covers, dir)
    local out, servers = {}, {}
    if type(http.request) ~= "function" then return out end
    for _, cover in ipairs(covers) do
        local base, id = tostring(cover.url or ""):match("^(https?://.-)/api/v1/manga/(%d+)/thumbnail$")
        if base then
            base = base:gsub("/jpeg$", "") -- the image converter's prefix
            local server = servers[base]
            if not server then
                server = { base = base, ids = {}, by_id = {}, headers = cover.headers }
                servers[base], servers[#servers + 1] = server, server
            end
            if not server.by_id[id] then server.ids[#server.ids + 1] = id; server.by_id[id] = {} end
            table.insert(server.by_id[id], cover.url)
        end
    end
    for _, server in ipairs(servers) do
        local mark = dir and (dir .. "/no-direct-" .. key(server.base) .. ".mark")
        local marked = mark and lfs.attributes(mark, "modification")
        if not (marked and os.time() - marked < Cache.NO_DIRECT_SECONDS) then
            local ok, res = pcall(function()
                return http:request({
                    url = server.base .. "/komahon/v1/covers?ids=" .. table.concat(server.ids, ","),
                    headers = server.headers, allow_http = server.base:match("^http://") ~= nil, full = true,
                    ok_codes = { 200, 404, 405 }, attempts = 1, timeout = 15,
                })
            end)
            if ok and type(res) == "table" and res.code ~= 200 then
                local file = mark and io.open(mark, "w")
                if file then file:close() end
            elseif ok and type(res) == "table" then
                local data = json.decode(res.body or "")
                for id, cover in pairs(type(data) == "table" and type(data.covers) == "table" and data.covers or {}) do
                    local url = type(cover) == "table" and cover.url
                    if server.by_id[id] and type(url) == "string" and url:match("^https://[^%s]+$")
                        and not url:find("[%z\r\n]") then
                        local referer = type(cover.referer) == "string" and cover.referer:match("^https?://[^%s]+$")
                            and not cover.referer:find("[%z\r\n]") and cover.referer or nil
                        for _, cover_url in ipairs(server.by_id[id]) do
                            out[cover_url] = { url = url, headers = referer and { Referer = referer } or {} }
                        end
                    end
                end
            end
        end
    end
    return out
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
    -- Complete, but sites pad files: a JPEG may have zero bytes after its
    -- end marker, a PNG or WebP a few bytes after theirs. Only a file cut
    -- short fails.
    local trimmed = tail:gsub("[%z%s]+$", "")
    if head:sub(1, 3) == "\255\216\255" and trimmed:sub(-2) == "\255\217" then return "jpg" end
    if head:sub(1, 8) == "\137PNG\013\010\026\010" and tail:find("IEND", 1, true) then return "png" end
    if (head:sub(1, 6) == "GIF87a" or head:sub(1, 6) == "GIF89a")
        and trimmed:sub(-1) == ";" then return "gif" end
    if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then
        local a, b, c, d = head:byte(5, 8)
        if a + b * 256 + c * 65536 + d * 16777216 + 8 <= size then return "webp" end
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
-- The image files of a chapter archive, in reading order.
local function cbz_pages(reader)
    local pages = {}
    for entry in reader:iterate() do
        if entry.mode == "file" and entry.path:lower():match("%.[a-z]+$")
            and ({ [".jpg"] = 1, [".jpeg"] = 1, [".png"] = 1, [".webp"] = 1, [".gif"] = 1 })[entry.path:lower():match("%.[a-z]+$")]
            and entry.size > 0 and entry.size <= 16 * 1024 * 1024 then
            pages[#pages + 1] = entry
        end
    end
    table.sort(pages, function(a, b) return a.path < b.path end)
    return pages
end

function Cache.thumbFromCbz(cbz, out)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    assert(reader:open(cbz), "chapter archive did not open")
    local pages = cbz_pages(reader)
    local pick = pages[1]
    for i = 1, math.min(#pages, 4) do
        if pages[i].size >= 20 * 1024 then pick = pages[i]; break end
    end
    local data = pick and reader:extractToMemory(pick.path)
    reader:close()
    assert(data and #data > 0, "no image in chapter")
    Cache.writeThumb(data, out, Cache.THUMB_W)
end

-- Page number `index` (1-based) of a chapter archive as the cover at `out`.
function Cache.pageFromCbz(cbz, index, out)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()
    assert(reader:open(cbz), "chapter archive did not open")
    local pages = cbz_pages(reader)
    local pick = pages[math.max(1, math.min(index or 1, #pages))]
    local data = pick and reader:extractToMemory(pick.path)
    reader:close()
    assert(data and #data > 0, "no image on that page")
    Cache.writeThumb(data, out, Cache.KEEP_W)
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
        client_factory = client_factory, worker = nil, pending = nil, failed = {},
        gen = 0 }, Cache)
end

-- Which covers exist is answered from a listing of the two folders kept in
-- memory. Asking the file system instead cost up to twelve look-ups per
-- missing cover, each a scan of the whole folder on the FAT storage of an
-- e-reader (a name that does not exist is never cached there), and the
-- library asks for every cover on every repaint and every poll.
local EXT_RANK = { jpg = 1, png = 2, webp = 3, gif = 4 }
local function list_covers(dir)
    local out, rank = {}, {}
    for name in lfs.dir(dir) do
        local base, ext = name:match("^([0-9a-f]+)%.([a-z]+)$")
        local r = base and EXT_RANK[ext]
        if r and (not rank[base] or r < rank[base]) then
            out[base], rank[base] = dir .. "/" .. name, r
        end
    end
    return out
end
local function dir_stamp(dir)
    return tostring(lfs.attributes(dir, "modification"))
end

-- Read both folders again (the worker child, pruning or "Clear cover cache"
-- changed them).
function Cache:rescan()
    self.stamp = dir_stamp(self.keep_dir) .. "|" .. dir_stamp(self.dir)
    self.in_keep, self.in_dir = list_covers(self.keep_dir), list_covers(self.dir)
    self.scanned = os.time()
end
-- Rescan when a folder changed behind our back (two look-ups of folders
-- that exist: cheap), and now and then anyway (FAT keeps folder times in
-- 2-second steps).
function Cache:_fresh()
    if not self.in_keep or os.time() - (self.scanned or 0) > 300
        or self.stamp ~= dir_stamp(self.keep_dir) .. "|" .. dir_stamp(self.dir) then
        self:rescan()
    end
end

-- url: the cover URL; alt: a stable id of the manga for the thumbnail made
-- from a downloaded chapter (used only when the real cover is missing).
function Cache:realPath(url)
    if type(url) ~= "string" or not url:match("^https?://") then return nil end
    if not self.in_keep then self:rescan() end
    local k = key(url)
    return self.in_keep[k] or self.in_dir[k]
end

function Cache:altPath(alt)
    if type(alt) ~= "string" then return nil end
    if not self.in_keep then self:rescan() end
    return self.in_keep[key(alt)]
end

function Cache:path(url, alt)
    return self:realPath(url) or self:altPath(alt)
end

-- A cover the reader picked (a page of a chapter) wins over the source's.
-- id: the manga's stable id; kept in keep/ with the other library covers.
function Cache:customPath(id)
    if type(id) ~= "string" then return nil end
    if not self.in_keep then self:rescan() end
    return self.in_keep[key("custom:" .. id)]
end

function Cache:setCustom(id, cbz, index)
    local out = self.keep_dir .. "/" .. key("custom:" .. id) .. ".jpg"
    local ok, err = pcall(Cache.pageFromCbz, cbz, index, out)
    if not ok then
        os.remove(out .. ".part")
        return false, err
    end
    self:rescan()
    self.gen = (self.gen or 0) + 1
    return true
end

function Cache:clearCustom(id)
    local path = self:customPath(id)
    if not path then return false end
    os.remove(path)
    self:rescan()
    self.gen = (self.gen or 0) + 1
    return true
end

-- Failures that count (file "fail-log.json" in the cache folder):
-- { [file name of the cover id] = { n = tries that failed, t = last time } }.
function Cache:_log()
    if self.fail_log then return self.fail_log end
    local log = {}
    local f = io.open(self.dir .. "/fail-log.json", "r")
    if f then
        local data = json.decode(f:read("*a") or "")
        f:close()
        if type(data) == "table" then log = data end
    end
    self.fail_log = log
    return log
end
function Cache:_saveLog()
    local log = self:_log()
    local file = io.open(self.dir .. "/fail-log.json.part", "w")
    if not file then return end
    file:write(json.encode(log))
    file:close()
    os.rename(self.dir .. "/fail-log.json.part", self.dir .. "/fail-log.json")
end
function Cache:_countFailure(url, now)
    local rec = self:_log()[key(url)] or { n = 0 }
    rec.n, rec.t = rec.n + 1, now
    self:_log()[key(url)] = rec
    self.log_dirty = true
end
--- True when a cover was tried the full number of times and is given up.
function Cache:gaveUp(url)
    local rec = type(url) == "string" and self:_log()[key(url)]
    return rec and rec.n > #Cache.RETRY_WAITS or false
end
--- Forget the failures of a cover (its address changed, or it arrived).
function Cache:forgive(url)
    if type(url) ~= "string" then return end
    self.failed[url] = nil
    if self:_log()[key(url)] then self:_log()[key(url)] = nil; self.log_dirty = true; self:_saveLog() end
end

function Cache:_failed(id)
    local t = id and self.failed[id]
    if t ~= nil and os.time() - t < Cache.FAIL_SECONDS then return true end
    if type(id) == "string" and id:match("^https?://") then
        local rec = self:_log()[key(id)]
        if rec then
            local wait = Cache.RETRY_WAITS[rec.n]
            if not wait then return true end
            return os.time() - (rec.t or 0) < wait
        end
    end
    return false
end

-- Move a cached cover into keep/ so pruning leaves it alone.
function Cache:_pin(path)
    local base = path:sub(#self.dir + 2)
    if path:sub(1, #self.dir + 1) ~= self.dir .. "/" or base:find("/") then return path end
    local target = self.keep_dir .. "/" .. base
    if os.rename(path, target) then
        local k = base:match("^([0-9a-f]+)%.")
        if k and self.in_keep then self.in_dir[k], self.in_keep[k] = nil, target end
        return target
    end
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
    -- The same when little memory is left: covers can wait.
    if (self.busy and self.busy()) or Memory.low(Cache.BACKFILL_MIN_MB) then
        if not self.backfill_retry then
            self.backfill_retry = function() self.backfill_retry = nil; self:_backfill() end
            UIManager:scheduleIn(30, self.backfill_retry)
        end
        return
    end
    -- Nothing to fetch without a network (chapter thumbnails are made when
    -- their manga is on screen).
    if self.online and not self.online() then return end
    -- The last batch got nothing (stopped, timed out, server down): do not
    -- fork a new one every time a screen is shown.
    if self.backfill_rest and os.time() < self.backfill_rest then return end
    local ok, items = pcall(self.backfill, Cache.MAX_IMAGES)
    if ok and type(items) == "table" and #items > 0 then self:start(items, true) end
end

function Cache:_poll()
    local worker = self.worker
    if not worker then return end
    local done = true
    for _, pid in ipairs(worker.pids) do
        if not ffiutil.isSubProcessDone(pid) then
            if os.time() - worker.started >= Cache.MAX_SECONDS then ffiutil.terminateSubProcess(pid) end
            if not ffiutil.isSubProcessDone(pid) then done = false end
        end
    end
    -- One listing of the folders tells what the children saved since the
    -- last tick (after the check above, so the last cover is not missed).
    self:rescan()
    local changed = false
    for _, item in ipairs(worker.items) do
        local path = self:path(item.cover_url, item.cover_alt)
        if path and path ~= item.cover_path then
            item.cover_path = path; changed = true; worker.saved = worker.saved + 1
        end
    end
    -- Screens that kept a drawn page (see App:_show) redraw when covers arrived.
    if changed then self.gen = self.gen + 1 end
    -- Background batches fetch covers that are not on screen: no repaint.
    if changed and self.on_update and not worker.background then self.on_update() end
    -- An update callback may close the grid and stop this worker.
    if self.worker ~= worker then return end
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
                    if kind ~= "net" then self:_countFailure(item.cover_url, now) end
                end
                if item.cover_cbz and not item.cover_path then self.failed["cbz:" .. item.cover_cbz] = t end
            end
        end
        if self.log_dirty then self.log_dirty = false; self:_saveLog() end
        if self.pending then
            local next_items = self.pending
            self.pending = nil
            self:start(next_items)
        elseif worker.saved > 0 and not worker.killed then
            -- Something arrived, so the network works: keep filling the library.
            self:_backfill()
        elseif worker.background and worker.saved == 0 then
            self.backfill_rest = now + Cache.BACKFILL_REST_SECONDS
        end
    else
        UIManager:scheduleIn(0.5, worker.poll)
    end
end

function Cache:start(items, background)
    self:_fresh()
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
            local cbz = item.cover_alt and not self:altPath(item.cover_alt) and item.cover_cbz or nil
            missing[#missing + 1] = { url = url, fail_mark = item.cover_fail_mark,
                headers = item.cover_headers, prefix = prefix,
                id = url or ("cbz:" .. tostring(cbz)),
                keep = item.cover_keep, cbz = cbz,
                alt_prefix = item.cover_alt and (self.keep_dir .. "/" .. key(item.cover_alt)) }
        end
    end
    local worker = self.worker
    -- Everything is cached already: the screen drew it, nothing to repaint.
    -- A worker that is running goes on (coming back to a page whose covers
    -- are all there must not kill and restart the batch that fills the rest
    -- of the library), but what it saves is no longer on screen.
    if #missing == 0 then
        if background then return true end
        self.pending = nil
        if worker then worker.background = true
        else self:_backfill() end -- use the idle worker for the rest of the library
        return true
    end
    -- Calls may arrive while a previous page's worker is still running.
    if worker then
        if background then return true end
        -- The same covers are being fetched already (a screen asks again
        -- when it is shown and after every repaint): let that worker finish.
        local covered = not worker.killed
        for _, cover in ipairs(missing) do
            if not worker.ids[cover.id] then covered = false; break end
        end
        if covered then
            for _, item in ipairs(visible) do worker.items[#worker.items + 1] = item end
            worker.background = false
            self.pending = nil
            return true
        end
        -- Stop work for the page no longer visible and retain only the newest
        -- request. The poller reaps the old child before starting its successor.
        self.pending = items
        worker.killed = true
        for _, pid in ipairs(worker.pids) do ffiutil.terminateSubProcess(pid) end
        return true
    end
    -- Two downloaders side by side: covers are small, so the time goes into
    -- connection setup and server latency, which overlap well.
    -- One child while other background work runs (memory), else two.
    local children = (background or (self.busy and self.busy()) or Memory.low(Cache.BACKFILL_MIN_MB)) and 1 or 2
    local shares = {}
    for n = 1, children do shares[n] = {} end
    for i, cover in ipairs(missing) do table.insert(shares[(i - 1) % children + 1], cover) end
    local function download_share(list)
        local http = self.client_factory and self.client_factory() or HTTP.new()
        -- One slow or dead cover must not use up the batch's time: the
        -- covers behind it would never be reached.
        http.MAX_ATTEMPTS = 2
        local started = os.time()
        local hosts = self.direct_hosts or DirectHosts.new()
        local direct = Cache.directAddresses(http, list, self.dir)
        for index, cover in ipairs(list) do
            if os.time() - started >= Cache.MAX_SECONDS then break end
            local ok, err = false, "no cover URL"
            local url_err
            if cover.url then
                local part = cover.prefix .. ".part"
                -- The cover on the source's own site first (one quick try),
                -- then the address the item came with.
                local tries = {}
                local site = direct[cover.url]
                if site and not hosts:refuses("cover", site.url) then
                    local urls, headers = Cache.request(site.url, site.headers)
                    for _, url in ipairs(urls) do tries[#tries + 1] = { url = url, headers = headers, direct = true } end
                end
                local urls, headers = Cache.request(cover.url, cover.headers)
                for _, url in ipairs(urls) do tries[#tries + 1] = { url = url, headers = headers } end
                local direct_failed, direct_dead
                for _, try in ipairs(tries) do
                    if not (try.direct and direct_dead) then
                        ok, err = pcall(function()
                            -- Plain http only for user-configured servers (Suwayomi) whose
                            -- cover URLs carry the server's auth headers.
                            http:download(try.url, part, try.headers, Cache.MAX_IMAGE_BYTES * 3, nil,
                                try.direct and { timeout = Cache.DIRECT_SECONDS, attempts = 1 }
                                or { allow_http = try.url:match("^http://") ~= nil, timeout = Cache.REQUEST_SECONDS })
                            local ext = image_type(part)
                            local final = cover.prefix .. "." .. ext
                            assert(os.rename(part, final))
                            if cover.keep then Cache.shrinkKept(final, cover.prefix) end
                        end)
                        if ok then
                            if try.direct then hosts:worked("cover", site.url)
                            -- The server had it, so it was the site, not the network.
                            elseif direct_failed then hosts:failed("cover", site.url) end
                            break
                        end
                        os.remove(part)
                        if try.direct then
                            direct_failed = true
                            -- The site cannot be reached: its other address will not either.
                            if tostring(err):find("Wi%-Fi") then direct_dead = true end
                        -- A dead network fails the same way for the next URL.
                        elseif tostring(err):find("Wi%-Fi") then break end
                    end
                end
                if not ok then url_err = err end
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
            local pid = Memory.fork(function()
                download_share(list)
                if n == 1 then prune(self.dir) end
            end, nil, "covers")
            if pid then pids[#pids + 1] = pid end
        end
    end
    if #pids == 0 then return false end
    local ids = {}
    for _, cover in ipairs(missing) do ids[cover.id] = true end
    worker = { pids = pids, items = visible, ids = ids, started = os.time(),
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
        self.stamp = nil -- the killed children may have saved covers: list again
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
    if removed > 0 then self:rescan() end
    return removed
end

return Cache
