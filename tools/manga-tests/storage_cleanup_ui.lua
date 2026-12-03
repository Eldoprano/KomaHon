-- Storage handling in the app: the one "Storage is full" message with its
-- way to the cleanup page, removing manga from the library with or without
-- their downloads, the library's "Delete downloads" confirmation, and the
-- Clean up storage page (More → Data and storage). Run via run.py.
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-storage-cleanup-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/Manga")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
app.covers.start = function() end
app.queue._schedule = function() end
app.queue.start = function() end
app.settings:saveSetting("download_dir", TMP .. "/Manga")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local function exists(path) return lfs.attributes(path, "mode") == "file" end
local KB = 1024

-- Captured dialogs.
local toasts, confirms, menus, shown = {}, {}, {}, {}
app.toast = function(_, t) toasts[#toasts + 1] = t end
app.message = function(_, t) toasts[#toasts + 1] = t end
app.confirm = function(_, text, ok_text, ok_cb) confirms[#confirms + 1] = { text = text, ok = ok_text, cb = ok_cb } end
app.menu = function(_, title, items) menus[#menus + 1] = { title = title, items = items } end
local real_show = UIManager.show
UIManager.show = function(um, widget, ...)
    if type(widget.text) == "string" and widget.text:find("Storage is full", 1, true) then shown[#shown + 1] = widget end
    return real_show(um, widget, ...)
end
local function menu_item(m, text)
    for _, it in ipairs(m.items) do if it.text == text then return it end end
end

-- A manga with chapters of `sizes` KB; read: chapter numbers marked read.
local function make(id, title, sizes, opts)
    opts = opts or {}
    local entry = app:entry("src", { id = id, title = title }, true)
    entry.chapters, entry.downloads, entry.read = {}, {}, {}
    local folder = TMP .. "/Manga/" .. title
    lfs.mkdir(folder)
    for i, kb in ipairs(sizes) do
        local cid = id .. "-c" .. i
        local path = folder .. "/Chapter " .. i .. ".cbz"
        local f = assert(io.open(path, "wb")); f:write(string.rep("z", kb * KB)); f:close()
        entry.chapters[i] = { id = cid, number = i, title = "Chapter " .. i }
        entry.downloads[cid] = { path = path, title = "Chapter " .. i, number = i }
        if opts.read and opts.read[i] then entry.read[cid] = true end
    end
    if opts.bookmark then entry.bookmarks = { [id .. "-c" .. opts.bookmark] = true } end
    app:setFavorite(entry, opts.favorite ~= false)
    return entry
end

-- One message for a full storage -------------------------------------------
local before = #shown
app:onStorageFull(12 * 1024 * KB)
local box = shown[#shown]
check(#shown == before + 1 and box.text:find("Storage is full (12 MB free)", 1, true), "full message shown: " .. tostring(box and box.text))
check(box.ok_text == "Free up space", "with a cleanup button")
app:onStorageFull(11 * 1024 * KB)
check(#shown == before + 1, "a second stop while it shows adds no message")
app:showTab("more")
box.ok_callback()
check(app:top().kind == "cleanup", "the button opens the cleanup page")
app:pop()
app:onStorageFull(10 * 1024 * KB)
check(#shown == before + 2, "after it was answered a new stop says it again")
shown[#shown].cancel_callback()

-- Remove from the library ---------------------------------------------------
local a = make("a", "Alpha", { 100, 200 })
local b = make("b", "Beta", { 50 })
local c = make("c", "Gamma", {})
-- A queued chapter of Alpha and its saved pages.
local item = app.queue:enqueue({ id = "src" }, a.manga, { id = "a-c3", title = "Chapter 3", number = 3 })
item.status = "queued"
local Download = dofile(app.HERE .. "download.lua")
local _, _, working = Download.paths(TMP .. "/Manga", "src", a.manga, { id = "a-c3", title = "Chapter 3", number = 3 })
os.execute("mkdir -p '" .. working .. "' && echo x > '" .. working .. "/0001'")

app:askRemoveFromLibrary({ a })
local m = menus[#menus]
check(m and m.title:find("Remove \"Alpha\" from the library?", 1, true) and m.title:find("2 downloaded chapters, 300 KB", 1, true),
    "remove asks, with count and size: " .. tostring(m and m.title))
check(menu_item(m, "Remove and delete downloads") and menu_item(m, "Remove, keep downloads") and menu_item(m, "Cancel"),
    "three choices")
local a_paths = { a.downloads["a-c1"].path, a.downloads["a-c2"].path }
local done = 0
app:askRemoveFromLibrary({ a }, function() done = done + 1 end)
menu_item(menus[#menus], "Remove and delete downloads").callback()
check(done == 1 and not a.favorite, "removed from the library")
check(not exists(a_paths[1]) and not exists(a_paths[2]) and next(a.downloads) == nil, "its downloads are deleted")
check(lfs.attributes(working, "mode") == nil, "its unfinished download's pages are deleted")
local still_queued = false
for _, it in ipairs(app.queue.items) do if it.manga and it.manga.id == "a" then still_queued = true end end
check(not still_queued, "its queued chapters are dropped")

local b_path = b.downloads["b-c1"].path
app:askRemoveFromLibrary({ b }, function() done = done + 1 end)
menu_item(menus[#menus], "Remove, keep downloads").callback()
check(done == 2 and not b.favorite and exists(b_path) and b.downloads["b-c1"], "keep downloads: removed, file stays")

local n_menus = #menus
app:askRemoveFromLibrary({ c }, function() done = done + 1 end)
check(#menus == n_menus and confirms[#confirms].text == "Remove \"Gamma\" from the library?", "no downloads: a plain question")
confirms[#confirms].cb()
check(done == 3 and not c.favorite, "removed")

-- From the manga page.
local d = make("d", "Delta", { 10 })
app:open("manga", { entry = d })
app:top():toggleFavorite()
check(menus[#menus].title:find("Remove \"Delta\"", 1, true), "manga page asks the same")
menu_item(menus[#menus], "Remove, keep downloads").callback()
check(not d.favorite and next(d.downloads), "manga page: removed, kept")
app:pop()

-- Library multi-select --------------------------------------------------------
local e = make("e", "Epsilon", { 30, 40 })
local f = make("f", "Zeta", { 70 })
local g = make("g", "Eta", {})
app:showTab("library")
local lib = app:top()
lib.selected = { [app:entryKey(e)] = true, [app:entryKey(f)] = true, [app:entryKey(g)] = true }
lib:deleteSelectedDownloads()
local q = confirms[#confirms]
check(q.text:find("Delete 3 downloaded chapters of 2 manga?", 1, true) and q.text:find("frees 140 KB", 1, true),
    "delete downloads asks with count and size: " .. q.text)
local e_path = e.downloads["e-c1"].path
q.cb()
check(not exists(e_path) and next(e.downloads) == nil and next(f.downloads) == nil and e.favorite and f.favorite,
    "downloads deleted, manga stay")
lib.selected = { [app:entryKey(g)] = true }
local n_confirms = #confirms
lib:deleteSelectedDownloads()
check(#confirms == n_confirms and toasts[#toasts]:find("No downloaded chapters", 1, true), "nothing to delete: says so")
lib.selected = { [app:entryKey(g)] = true }
lib:removeSelected()
check(confirms[#confirms].text == "Remove \"Eta\" from the library?", "library remove without downloads")
lib.selected = { [app:entryKey(g)] = true, [app:entryKey(e)] = true }
lib:removeSelected()
check(confirms[#confirms].text == "Remove 2 manga from the library?", "library remove of several")

-- Clean up storage ----------------------------------------------------------
local big = make("h", "Huge", { 300, 200, 100 }, { read = { [1] = true, [2] = true }, bookmark = 2 })
local small = make("i", "Small", { 20, 20 }, { read = { [1] = true } })
local loose = make("j", "Browsed", { 150 }, { favorite = false })
app:showTab("more")
app:open("options", { kind = "storage" })
local function row(screen, title)
    for _, r in ipairs(screen.rows or {}) do if r.title == title then return r end end
end
local link = row(app:top(), "Clean up storage")
check(link, "Downloads and storage links to the cleanup page")
link.cb()
local s = app:top()
check(s.kind == "cleanup" and row(s, "Used by downloads").subtitle:find("Measuring", 1, true), "measures first")
check(row(s, "Free space").subtitle:find(" free of ", 1, true), "free space at the top")
s.SCAN_FILES = 1 -- measure in many small slices
local slices = 0
while not s.scan.done do s:runScan(); slices = slices + 1; check(slices < 50, "scan ends") end
check(slices > 1, "measured in slices (" .. slices .. ")")
s = app:top()
local used = row(s, "Used by downloads").subtitle
-- Huge 600 + Browsed 150 + Small 40 + Beta 50 + Delta 10 = 850 KB, 8 chapters, 5 manga
check(used == "850 KB · 8 chapters of 5 manga", "total used: " .. used)
local order = {}
local seen_header = false
for _, r in ipairs(s.rows) do
    if r.header then seen_header = true
    elseif seen_header then order[#order + 1] = r.title end
end
check(table.concat(order, ",") == "Huge,Browsed,Beta,Small,Delta", "largest first: " .. table.concat(order, ","))
check(row(s, "Huge").subtitle == "600 KB · 3 chapters", "size and count: " .. row(s, "Huge").subtitle)
check(row(s, "Browsed").subtitle:find("not in library", 1, true), "manga outside the library are listed too")
check(s.scan.keys == nil, "the key list is dropped once measured")

-- One manga's downloads.
row(s, "Browsed").cb()
q = confirms[#confirms]
check(q.text:find("Delete 1 downloaded chapter of \"Browsed\"?", 1, true) and q.text:find("frees 150 KB", 1, true), q.text)
q.cb()
s = app:top()
check(not row(s, "Browsed") and row(s, "Used by downloads").subtitle == "700 KB · 7 chapters of 4 manga",
    "row gone, totals updated: " .. row(s, "Used by downloads").subtitle)

-- Read chapters across the library (Huge: 1 read, 2 read but bookmarked; Small: 1 read).
local huge1, huge2, huge3 = big.downloads["h-c1"].path, big.downloads["h-c2"].path, big.downloads["h-c3"].path
row(s, "Delete read chapters").cb()
q = confirms[#confirms]
check(q.text:find("Delete 2 read chapters of 2 manga?", 1, true) and q.text:find("frees 320 KB", 1, true), q.text)
q.cb()
check(not exists(huge1) and exists(huge2) and exists(huge3), "read deleted; bookmarked and unread kept")
check(not small.downloads["i-c1"] and small.downloads["i-c2"], "in every manga")
s = app:top()
while not s.scan.done do s:runScan() end
check(row(s, "Used by downloads").subtitle == "380 KB · 5 chapters of 4 manga", "measured again: " .. row(s, "Used by downloads").subtitle)

-- Paused by a full storage: the page offers to resume.
check(not row(s, "Resume downloads"), "no resume row normally")
app.queue.storage_full, app.queue.paused = true, true
s:refresh()
local resume = row(app:top(), "Resume downloads")
check(resume, "resume row while paused for storage")
resume.cb()
check(not app.queue:isPaused() and not app.queue.storage_full, "resumed")

app:closeAll()
app.queue:stop()
os.execute("rm -rf " .. TMP)
print("Storage cleanup UI tests passed: " .. checks .. " checks")
os.exit(0)
