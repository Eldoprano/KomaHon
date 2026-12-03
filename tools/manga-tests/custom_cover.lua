-- "Use this page as cover" (reader menu, More) and the library's chapter
-- badge. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local TMP = "/tmp/mangalibrary-custom-cover-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
local HERE = app.HERE
app.covers.start = function() end
app.queue._schedule = function() end
app.queue._save = function() end
app.queue.start = function() end
local Zip = dofile(HERE .. "zip.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local function read(path) local f = assert(io.open(path, "rb")); local d = f:read("*a"); f:close(); return d end

local entries = {}
for i = 1, 3 do
    local bb = Blitbuffer.new(300, 450, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:paintRect(20, 20 + i * 100, 260, 60, Blitbuffer.COLOR_BLACK)
    local p = TMP .. string.format("/p%02d.png", i)
    bb:writePNG(p); bb:free()
    entries[i] = { path = p, name = string.format("%04d.png", i) }
end
local cbz = TMP .. "/c1.cbz"
Zip.write(cbz, entries)

local entry = app:entry("mangadex", { id = "cc1", title = "Cover test" }, true)
entry.chapters = { { id = "cc1-a", number = 12, title = "A" }, { id = "cc1-b", number = 13.5, title = "B" } }
check(not app:hasCustomCover(entry), "no custom cover at first")
check(app:coverPath(entry) == nil, "no cover at all at first")

local ok, err = app:setCoverFromPage(entry, cbz, 1)
check(ok, "page 1 as cover: " .. tostring(err))
check(app:hasCustomCover(entry), "custom cover set")
local first = app:coverPath(entry)
check(first and read(first):sub(1, 2) == "\255\216", "the cover is a JPEG")
local first_bytes = read(first)

check(app:setCoverFromPage(entry, cbz, 3), "page 3 as cover")
check(read(app:coverPath(entry)) ~= first_bytes, "another page gives another cover")
check(app:setCoverFromPage(entry, cbz, 99), "a page past the end takes the last one")

check(not app:setCoverFromPage(entry, TMP .. "/nope.cbz", 1), "a missing chapter file is refused")
check(app:hasCustomCover(entry), "a failed change keeps the old cover")

app:clearCustomCover(entry)
check(not app:hasCustomCover(entry) and app:coverPath(entry) == nil, "back to the original cover")

-- Pruning keeps the custom cover of a library manga.
entry.favorite = true
check(app:setCoverFromPage(entry, cbz, 2), "set again")
app:pruneCovers()
check(app:hasCustomCover(entry), "pruning keeps the custom cover of a library manga")

-- The chapter badge: the chapter in progress or next unread, as a number.
local Library = dofile(HERE .. "ui/library.lua")
check(Library.chapterText({ app = app }, entry) == "12", "badge: first unread chapter")
entry.read = { ["cc1-a"] = true }
app._next_cache = nil
check(Library.chapterText({ app = app }, entry) == "13.5", "badge: decimal chapter number")
entry.read = { ["cc1-a"] = true, ["cc1-b"] = true }
app._next_cache = nil
check(Library.chapterText({ app = app }, entry) == nil, "badge: nothing when everything is read")
check(app:pref("show_chapter_badge") == false and app:pref("show_unread_badge") == false
    and app:pref("show_download_badge") == false, "badges are off by default")

print("custom_cover: " .. checks .. " checks passed")
os.exit(0)
