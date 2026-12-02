-- Chapters inside an old volume CBZ (several chapters joined in one file by
-- earlier versions, e.g. "Volume 01 - Egg 1-Egg 10.cbz"), read with the real
-- ReaderUI (SDL dummy display). Run via run.py.
--  * legacyvolume.lua finds the chapter boundaries (the "NNN - label/"
--    folders) and copies one chapter out into a CBZ of its own;
--  * opening chapter 2 shows chapter 2's pages only, at the page saved for
--    it (a page of the whole volume before), its last page marks it read and
--    tells the trackers 2; the next chapter opens after it as chapter 3;
--  * the volume goes once no chapter is left in it;
--  * "keep read chapters": older read downloads are deleted, a chapter still
--    in a volume only together with every other chapter in that volume.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local TMP = "/tmp/mangalibrary-legacy-volume-reading-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/Manga/Egg")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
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
app.message = function() end
local LegacyVolume = dofile(HERE .. "legacyvolume.lua")
local Zip = dofile(HERE .. "zip.lua")
local make_volume = dofile(root .. "/tools/manga-tests/legacy_volume.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local function later(t, fn)
    UIManager:scheduleIn(t, function()
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then print("FAIL: " .. err); io.stdout:flush(); os.exit(1) end
    end)
end
local function exists(path) return lfs.attributes(path, "mode") == "file" end

local image = TMP .. "/page.png"
do
    local bb = Blitbuffer.new(300, 450, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:paintRect(20, 20, 260, 60, Blitbuffer.COLOR_BLACK)
    bb:writePNG(image)
    bb:free()
end
local folder = TMP .. "/Manga/Egg"
local volume = make_volume(root, folder .. "/Volume 01 - Egg 1-Egg 3.cbz",
    { { "Egg 1", 2 }, { "Egg 2", 3 }, { "Egg 3", 2 } }, image)

-- ------------------------------------------------------------ boundaries
local parts = LegacyVolume.chapters(volume)
check(parts and #parts == 3, "three chapters in the volume")
check(parts[1].first == 1 and parts[1].last == 2 and parts[2].first == 3 and parts[2].last == 5
    and parts[3].first == 6 and parts[3].last == 7, "chapter boundaries from the page folders")
check(LegacyVolume.find(parts, "Egg 2") == parts[2] and LegacyVolume.find(parts, "Egg 9") == nil, "chapters by label")
do -- a chapter CBZ (flat pages) is not a volume
    local plain = TMP .. "/plain.cbz"
    Zip.write(plain, { { path = image, name = "0001.png" } })
    check(LegacyVolume.chapters(plain) == nil, "a plain chapter CBZ is not a volume")
    -- Copying one chapter out: a CBZ MuPDF opens, with that chapter's pages.
    local out = TMP .. "/out.cbz"
    local got = LegacyVolume.extract(volume, "Egg 2", out)
    check(got.first == 3 and #got.pages == 3 and exists(out) and not exists(out .. ".part"), "chapter copied out")
    local doc = require("document/documentregistry"):openDocument(out)
    check(doc and doc:getPageCount() == 3, "the copied chapter opens with 3 pages")
    doc:close()
    local ok = pcall(LegacyVolume.extract, volume, "Egg 9", TMP .. "/none.cbz")
    check(not ok and not exists(TMP .. "/none.cbz") and not exists(TMP .. "/none.cbz.part"), "unknown chapter: nothing written")
    os.remove(out)
end

-- ------------------------------------------------------ deleting volumes
do
    local v2 = make_volume(root, folder .. "/Volume 02 - M1-M2.cbz", { { "M1", 1 }, { "M2", 1 } }, image)
    local single = folder .. "/M3.cbz"
    Zip.write(single, { { path = image, name = "0001.png" } })
    local e = app:entry("mangadex", { id = "barrier", title = "Barrier" }, true)
    e.chapters = { { id = "m1", number = 1, title = "M1" }, { id = "m2", number = 2, title = "M2" },
        { id = "m3", number = 3, title = "M3" } }
    e.downloads = { m1 = { path = v2, volume_member = "M1" }, m2 = { path = v2, volume_member = "M2" },
        m3 = { path = single } }
    e.read = { m1 = true, m2 = true, m3 = true }
    app:setPref("keep_read_chapters", 2)
    app:pruneReadBacklog(e, "m3")
    check(exists(v2) and e.downloads.m1 and e.downloads.m2, "keep 2: M1 is out of the backlog, M2 is not: the volume stays")
    e.bookmarks = { m1 = true }
    app:setPref("keep_read_chapters", 1)
    app:pruneReadBacklog(e, "m3")
    check(exists(v2) and e.downloads.m1, "a bookmarked chapter is kept, and with it the volume")
    e.bookmarks = nil
    app:pruneReadBacklog(e, "m3")
    check(not exists(v2) and not e.downloads.m1 and not e.downloads.m2 and exists(single),
        "keep 1: both chapters of the volume are out: the volume goes, M3 stays")
    e.read.m3 = nil
    e.downloads.m3.path = single
    app:setPref("keep_read_chapters", false)
    check(app:pruneReadBacklog(e, "m3") == 0 and exists(single), "keep all: nothing deleted")
    app.library[app:entryKey(e)] = nil
end
app:setPref("keep_read_chapters", nil) -- the default: 3

-- ---------------------------------------------------- reading the chapters
local entry = app:entry("mangadex", { id = "egg", title = "Egg" }, true)
local ch = {}
for i = 1, 3 do ch[i] = { id = "c" .. i, number = i, title = "Egg " .. i } end
entry.chapters = { ch[1], ch[2], ch[3] }
entry.downloads = {}
for i = 1, 3 do entry.downloads["c" .. i] = { path = volume, volume_member = "Egg " .. i, title = "Egg " .. i, number = i } end
entry.read = { c1 = true }
entry.last_page = { c2 = 4 } -- saved while the whole volume was open: page 2 of Egg 2
entry.trackers = { anilist = { remote_id = 1 } }
app:setFavorite(entry, true)
local tracked = {}
app.updateTrackers = function(_, _, n) tracked[#tracked + 1] = n end
app:setPref("open_next_at_end", "always")

local ReaderUI = require("apps/reader/readerui")
app:openChapter(entry, ch[2])
local split2 = entry.downloads.c2.path
check(split2 == folder .. "/Egg 2.cbz" and exists(split2) and not entry.downloads.c2.volume_member,
    "Egg 2 copied out of the volume before opening")
check(entry.downloads.c2.pages == 3 and entry.last_page.c2 == 2, "saved page now counts within the chapter")
check(exists(volume) and entry.downloads.c1.path == volume and entry.downloads.c3.path == volume,
    "the volume stays while chapters are left in it")
later(2.5, function()
    local ui = ReaderUI.instance
    check(ui and ui.document and ui.document.file == split2, "reader shows Egg 2's own file")
    check(ui.document:getPageCount() == 3, "page count is Egg 2's: " .. tostring(ui.document:getPageCount()))
    check(ui.paging.current_page == 2, "resumed at page 2 of Egg 2, got " .. tostring(ui.paging.current_page))
    check(app.reading and app.reading.chapter_id == "c2" and not app.reading.member, "reading Egg 2 as a chapter")
    ui:handleEvent(Event:new("GotoPage", 3))
    check(entry.read.c2 and not entry.read.c3, "last page of Egg 2: Egg 2 read")
    check(tracked[#tracked] == 2, "trackers told chapter 2, got " .. tostring(tracked[#tracked]))
    check(exists(split2), "keep 3: Egg 1 and Egg 2 are within the backlog")
    -- Past the last page: the next chapter (policy "always"; the transition
    -- page leads to the same open_next).
    ui.paging:onGotoViewRel(1)
    later(2.5, function()
        local ui2 = ReaderUI.instance
        local split3 = entry.downloads.c3.path
        check(split3 == folder .. "/Egg 3.cbz" and exists(split3), "Egg 3 copied out when it came next")
        check(ui2 and ui2.document.file == split3 and ui2.document:getPageCount() == 2,
            "reader shows Egg 3 only")
        check(ui2.paging.current_page == 1, "Egg 3 starts at its page 1")
        check(app.reading.chapter_id == "c3", "reading state follows: Egg 3")
        check(exists(volume) and entry.downloads.c1.volume_member, "Egg 1 still in the volume")
        ui2:handleEvent(Event:new("GotoPage", 2))
        check(entry.read.c3 and tracked[#tracked] == 3, "Egg 3 read, trackers told 3")
        check(exists(split2) and exists(volume), "keep 3: nothing older than Egg 1")
        -- Keep 1: Egg 2's own file goes, and Egg 1 was the last chapter in
        -- the volume, so the volume goes too; the open chapter stays.
        app:setPref("keep_read_chapters", 1)
        app:pruneReadBacklog(entry, "c3")
        check(not exists(split2) and entry.downloads.c2 == nil, "Egg 2 deleted")
        check(not exists(volume) and entry.downloads.c1 == nil, "volume deleted with its last chapter")
        check(exists(split3) and entry.downloads.c3, "the open chapter stays")
        -- A volume whose last chapter was copied out is deleted at once.
        local v3 = make_volume(root, folder .. "/Volume 03 - Egg 4.cbz", { { "Egg 4", 2 } }, image)
        entry.chapters = { ch[1], ch[2], ch[3], { id = "c4", number = 4, title = "Egg 4" } }
        entry.downloads.c4 = { path = v3, volume_member = "Egg 4" }
        app:unbundleChapter(entry, "c4")
        check(entry.downloads.c4.path == folder .. "/Egg 4.cbz" and not exists(v3), "single-chapter volume replaced")
        ui2:onClose()
        print("legacy volume reading: " .. checks .. " checks passed")
        io.stdout:flush()
        os.exit(0)
    end)
end)
UIManager:scheduleIn(30, function() print("FAIL: timed out"); io.stdout:flush(); os.exit(1) end)
UIManager:run()
