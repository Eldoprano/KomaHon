-- Reading online: the preview grows in place as pages arrive (no rewrite
-- of the pages it has), MuPDF reads it at every step, and a page the
-- preview has never makes the reader reopen.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-stream-preview-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local Blitbuffer = require("ffi/blitbuffer")
local DocumentRegistry = require("document/documentregistry")
local lfs = require("libs/libkoreader-lfs")
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local Zip = dofile(HERE .. "zip.lua")
local Stream = dofile(HERE .. "stream.lua")
local Download = dofile(HERE .. "download.lua")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
local function size_of(path) return lfs.attributes(path, "size") end

-- A real page: a JPEG of its own size, so a page says which one it is.
local function jpeg(path, w, h)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:paintRect(10, 10, w - 20, h - 20, Blitbuffer.COLOR_BLACK)
    assert(bb:writeToFile(path, "jpg", 80) ~= false)
    bb:free()
end
-- Page sizes as "WxH" in pixels (MuPDF gives points at the image's 96 dpi).
local function dims(path)
    local doc = assert(DocumentRegistry:openDocument(path))
    local out = { n = doc:getPageCount() }
    for i = 1, out.n do
        local d = doc:getNativePageDimensions(i)
        out[i] = math.floor(d.w * 96 / 72 + 0.5) .. "x" .. math.floor(d.h * 96 / 72 + 0.5)
    end
    doc:close()
    return out
end
-- KOReader keeps page sizes by file and modification time, in whole seconds.
local clock = os.time() - 1000
local function tick(path)
    clock = clock + 1
    lfs.touch(path, clock, clock)
end

-- Zip.append: new slots, a slot replaced, the directory in slot order.
do
    local a, b, c = tmp .. "/a.jpg", tmp .. "/b.jpg", tmp .. "/c.jpg"
    jpeg(a, 100, 150); jpeg(b, 120, 150); jpeg(c, 140, 150)
    local path = tmp .. "/grow.cbz"
    local state = Zip.append(path, nil, { [1] = { path = a, name = "0001.jpg" }, [3] = { path = a, name = "0003.jpg" } })
    tick(path)
    local d = dims(path)
    check(d.n == 2 and d[1] == "100x150" and d[2] == "100x150", "a new archive: " .. d.n .. " " .. table.concat(d, " "))
    local first_size = size_of(path)
    local state2 = Zip.append(path, state, { [2] = { path = b, name = "0002.jpg" }, [3] = { path = c, name = "0003.jpg" } })
    tick(path)
    d = dims(path)
    check(d.n == 3 and d[1] == "100x150" and d[2] == "120x150" and d[3] == "140x150", "one page added, one replaced: "
        .. table.concat(d, " "))
    check(state.data_end < state2.data_end and size_of(path) > first_size, "the file grew")
    check(state.slots[2] == nil, "the earlier state is left as it was")
    local grown = size_of(path)
    check(grown - first_size < size_of(b) + size_of(c) + 400, "only the new pages were written")
end

-- The preview of a chapter that is downloading.
local app = { downloadDir = function() return tmp .. "/Manga" end, entryKey = function() return "src:m1" end,
    toast = function() end }
local entry = { source = "src", manga = { id = "m1", title = "Stream manga" } }
local chapter = { id = "c1", title = "Chapter 1", number = 1 }
local job = { id = "1", source_id = "src", manga = entry.manga, chapter = chapter, total = 6, done = 2, status = "downloading" }
local _, _, working = Download.paths(tmp .. "/Manga", "src", entry.manga, chapter)
os.execute("mkdir -p '" .. working .. "'")
local function arrive(i)
    local page = working .. "/" .. string.format("%04d", i)
    jpeg(page, 200 + i * 10, 300)
    local f = assert(io.open(page .. ".ok", "w")); f:write("x\n1\n1\n"); f:close()
end
arrive(1); arrive(2)
local stream = Stream.new(app, entry, chapter, job)
stream:build()
local d = dims(stream.path)
local placeholder = d[3]
check(d.n == 6 and d[1] == "210x300" and d[2] == "220x300", "first pages and the page count")
check(d[3] == d[6] and d[3] ~= "230x300", "a placeholder for each page still to come")
check(stream.built == 2 and stream:shows(1) and stream:shows(2) and not stream:shows(3), "what the preview has")

-- More pages arrive, one of them out of order (the reader asked for it).
arrive(3); arrive(6)
local before = size_of(stream.path)
stream:build()
d = dims(stream.path)
check(d.n == 6 and d[3] == "230x300" and d[6] == "260x300" and d[4] == placeholder and d[1] == "210x300",
    "new pages took their places: " .. table.concat(d, " "))
check(stream.built == 4 and stream:shows(6) and not stream:shows(5), "built set follows")
local page3, page6 = working .. "/0003", working .. "/0006"
check(size_of(stream.path) - before < size_of(page3) + size_of(page6) + 600, "pages 1 and 2 were not written again")
local same = size_of(stream.path)
stream:build()
check(size_of(stream.path) == same, "nothing new: the file is not touched")

-- Page turns. Only a page the preview lacks makes the reader reopen.
local reopened, wanted = {}, nil
stream.reopen = function(_, _, page, path) reopened[#reopened + 1] = { page = page, path = path } end
stream.want = function(_, page) wanted = page end
stream:onPage({}, 2)
check(#reopened == 0 and wanted == 2, "a page that is there: no reopen; the download follows the reader")
stream:onPage({}, 5)
check(#reopened == 0 and wanted == 5 and stream.waiting == 5, "a page still downloading: asked for next, no reopen, no wait")
arrive(4)
stream:onPage({}, 4)
check(#reopened == 1 and reopened[1].page == 4 and reopened[1].path == nil and stream:shows(4),
    "a page that arrived meanwhile: put in and reopened there")
-- The download finished. Pages the preview has stay as they are.
stream.final_ready = tmp .. "/Manga/final.cbz"
stream:onPage({}, 1); stream:onPage({}, 6)
check(#reopened == 1, "finished: no reopen for pages already shown")
stream:onPage({}, 5)
check(#reopened == 2 and reopened[2].path == stream.final_ready, "the missing page opens the finished chapter")

-- Written twice within a second, the preview still has two different
-- times (KOReader would show the page it drew for the first one).
do
    local t1 = lfs.attributes(stream.path, "modification")
    arrive(5)
    stream.final_ready = nil
    stream:build()
    check(lfs.attributes(stream.path, "modification") > t1, "every version of the preview has its own time")
    d = dims(stream.path)
    check(stream.built == 6 and d[5] == "250x300", "the last page is in: " .. table.concat(d, " "))
    -- A stream started anew (the chapter opened again) writes all of it.
    local s2 = Stream.new(app, entry, chapter, job)
    s2:build()
    check(s2.built == 6 and lfs.attributes(s2.path, "size") < lfs.attributes(working .. "/0001", "size") * 8,
        "a fresh preview holds each page once")
end
print("stream_preview: " .. checks .. " checks passed")
