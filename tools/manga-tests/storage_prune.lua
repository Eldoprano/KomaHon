-- Nothing piles up on the device: forgotten browsed manga, sidecars and
-- History of deleted chapters, covers of removed manga, stray previews.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-prune-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters' '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local lfs = require("libs/libkoreader-lfs")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
app.settings:saveSetting("download_dir", tmp .. "/Manga")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
local function touch(path) local f = assert(io.open(path, "w")); f:write("x"); f:close() end

-- Browsed-only manga are forgotten; anything of the reader's keeps one.
local fav = app:entry("mangadex", { id = "fav", title = "Fav", cover_url = "https://example.org/fav.jpg" })
app:setFavorite(fav, true)
app:entry("mangadex", { id = "bare", title = "Just browsed" })
local read = app:entry("mangadex", { id = "read", title = "Read once" }); read.read = { c1 = true }
local hist = app:entry("mangadex", { id = "hist", title = "Opened" }); hist.history = { chapter_id = "c1", time = 1 }
app.queue.items = { { id = "q", status = "queued", source_id = "mangadex", manga = { id = "queued" }, chapter = { id = "c" } } }
app:entry("mangadex", { id = "queued", title = "In the queue" })
app:flush()
local ldir = app:libraryDir()
local files_before = 0
for name in lfs.dir(ldir) do if name:match("%.lua$") then files_before = files_before + 1 end end
app:pruneStorage()
app:flush()
check(app.library["mangadex:fav"] and app.library["mangadex:read"] and app.library["mangadex:hist"]
    and app.library["mangadex:queued"], "library, read, opened and queued manga stay")
check(app.library["mangadex:bare"] == nil, "a manga only browsed is forgotten")
local files_after = 0
for name in lfs.dir(ldir) do if name:match("%.lua$") then files_after = files_after + 1 end end
check(files_after == files_before - 1, "its file is gone: " .. files_before .. " -> " .. files_after)

-- Deleting a chapter takes its sidecar, History entry and empty folder.
local folder = tmp .. "/Manga/MangaDex/Fav"
os.execute("mkdir -p '" .. folder .. "/Chapter 1.sdr'")
local cbz = folder .. "/Chapter 1.cbz"
touch(cbz); touch(folder .. "/Chapter 1.sdr/metadata.cbz.lua")
local ReadHistory = require("readhistory")
ReadHistory:addItem(cbz)
fav.downloads = { c1 = { path = cbz } }
check(app:deleteDownloads(fav, { "c1" }, true) == 1, "chapter deleted")
check(lfs.attributes(folder .. "/Chapter 1.sdr", "mode") == nil, "sidecar folder removed")
check(lfs.attributes(folder, "mode") == nil, "empty manga folder removed")
check(lfs.attributes(tmp .. "/Manga", "mode") == "directory", "download folder itself stays")
local in_history = false
for _, item in ipairs(ReadHistory.hist) do if item.file == cbz then in_history = true end end
check(not in_history, "History entry removed")

-- keep/ only holds covers of manga in the library.
local kd = app.covers.keep_dir
local CoverCache = dofile(root .. "/plugins/mangalibrary.koplugin/covercache.lua")
local mine = kd .. "/" .. CoverCache.key("https://example.org/fav.jpg") .. ".jpg"
local thumb = kd .. "/" .. CoverCache.key("entry:mangadex:fav") .. ".jpg"
local gone = kd .. "/" .. CoverCache.key("https://example.org/removed.jpg") .. ".jpg"
touch(mine); touch(thumb); touch(gone)
app:pruneCovers()
check(lfs.attributes(gone, "mode") == nil, "cover of a removed manga deleted")
check(lfs.attributes(mine, "mode") == "file" and lfs.attributes(thumb, "mode") == "file",
    "covers and chapter thumbnails of library manga kept")

-- A preview left by a crash is removed at start-up.
local sdir = DataStorage:getDataDir() .. "/cache/mangalibrary-stream"
os.execute("mkdir -p '" .. sdir .. "'")
touch(sdir .. "/deadbeef00000000.cbz")
app:pruneStorage()
check(lfs.attributes(sdir .. "/deadbeef00000000.cbz", "mode") == nil, "stray preview removed")
-- Page checkpoints of a download nobody finished: gone after 3 days,
-- unless a queued job still needs them.
do
    os.execute("mkdir -p '" .. tmp .. "/Manga/MangaDex/Old/.Chapter 9.pages' '" .. tmp .. "/Manga/MangaDex/Old/.Chapter 10.pages'")
    touch(tmp .. "/Manga/MangaDex/Old/.Chapter 9.pages/0001")
    local Download = dofile(root .. "/plugins/mangalibrary.koplugin/download.lua")
    local manga, chapter = { id = "old", title = "Old" }, { id = "c10", title = "Chapter 10" }
    local _, _, needed = Download.paths(tmp .. "/Manga", "mangadex", manga, chapter)
    os.execute("mkdir -p '" .. needed .. "'")
    app.queue.items = { { id = "q2", status = "failed", source_id = "mangadex", manga = manga, chapter = chapter } }
    local old = os.time() - 4 * 86400
    lfs.touch(tmp .. "/Manga/MangaDex/Old/.Chapter 9.pages", old, old)
    lfs.touch(needed, old, old)
    local Async = dofile(root .. "/plugins/mangalibrary.koplugin/async.lua")
    app:pruneWorkingDirs()
    local deadline = os.time() + 10
    while Async.running > 0 and os.time() < deadline do
        require("ffi/util").usleep(100000)
        require("ui/uimanager"):_checkTasks()
    end
    check(lfs.attributes(tmp .. "/Manga/MangaDex/Old/.Chapter 9.pages", "mode") == nil, "abandoned checkpoints removed")
    check(lfs.attributes(needed, "mode") == "directory", "checkpoints of a queued job kept")
end
print("storage prune: " .. checks .. " checks passed")
os.exit(0)
