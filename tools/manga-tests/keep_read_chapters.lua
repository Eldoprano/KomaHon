-- "Keep read chapters" (App:pruneReadBacklog): when a chapter is finished,
-- the downloads of read chapters before the last N read ones are deleted.
-- Unread and bookmarked chapters and the open file stay. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-keep-read-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/Manga/Keep")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
app.covers.start = function() end
app.queue._schedule = function() end
app.queue._save = function() end
app.queue.start = function() end
app.message = function() end
local Zip = dofile(app.HERE .. "zip.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local function exists(path) return lfs.attributes(path, "mode") == "file" end

local folder = TMP .. "/Manga/Keep"
local entry = app:entry("mangadex", { id = "keep", title = "Keep" }, true)
entry.chapters, entry.downloads, entry.read = {}, {}, {}
local paths = {}
for i = 1, 6 do
    local id = "c" .. i
    entry.chapters[i] = { id = id, number = i, title = "Chapter " .. i }
    paths[i] = folder .. "/Chapter " .. i .. ".cbz"
    Zip.write(paths[i], { { path = root .. "/resources/koreader.png", name = "0001.png" } })
    entry.downloads[id] = { path = paths[i] }
end
for i = 1, 5 do entry.read["c" .. i] = true end -- chapter 6 is unread

check(app:pref("keep_read_chapters") == 3, "default: keep the last 3 read chapters")
-- Finished chapter 5: 3, 4, 5 stay; 1 and 2 go.
check(app:pruneReadBacklog(entry, "c5") == 2, "two older read chapters deleted")
check(not exists(paths[1]) and not exists(paths[2]) and not entry.downloads.c1 and not entry.downloads.c2,
    "chapters 1 and 2 deleted")
check(exists(paths[3]) and exists(paths[4]) and exists(paths[5]) and exists(paths[6]), "3 to 6 stay")

-- Bookmarked chapters and the open file stay; unread ones are never touched.
entry.bookmarks = { c3 = true }
app.reading = { key = app:entryKey(entry), chapter_id = "c4", path = paths[4] }
app:setPref("keep_read_chapters", 1)
check(app:pruneReadBacklog(entry, "c5") == 0, "bookmarked and open chapters kept")
check(exists(paths[3]) and exists(paths[4]) and exists(paths[6]), "3 (bookmark), 4 (open), 6 (unread) stay")
entry.bookmarks, app.reading = nil, nil
check(app:pruneReadBacklog(entry, "c5") == 2 and not exists(paths[3]) and not exists(paths[4])
    and exists(paths[5]) and exists(paths[6]), "keep 1: only the finished chapter and the unread one stay")

-- "All": nothing is deleted.
Zip.write(paths[1], { { path = root .. "/resources/koreader.png", name = "0001.png" } })
entry.downloads.c1 = { path = paths[1] }
app:setPref("keep_read_chapters", false)
check(app:pruneReadBacklog(entry, "c5") == 0 and exists(paths[1]), "keep all: nothing deleted")

os.execute("rm -rf " .. TMP)
print("keep read chapters: " .. checks .. " checks passed")
