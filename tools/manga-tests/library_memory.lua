-- The library in memory stays small: file texts are hashes, Mihon's large
-- data and the chapter lists stay in their files until something reads
-- them, and the files are what older builds wrote and read.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-library-memory-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp)
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters' '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local lfs = require("libs/libkoreader-lfs")
local dump = require("dump")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
local Store = getmetatable(app.store) -- the app's copy of coldstore.lua
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
local function read_file(path) local f = assert(io.open(path, "rb")); local t = f:read("*a"); f:close(); return t end
-- What an older build does with a file: run it, take the table.
local function old_load(path)
    local fn = assert(loadstring(read_file(path)))
    setfenv(fn, {})
    return fn()
end
local ldir, cdir = app:libraryDir(), app:chapterDir()
local sha2 = require("ffi/sha2")
local function entry_path(key) return ldir .. "/" .. sha2.md5(key) .. ".lua" end
local function chapter_path(key) return cdir .. "/" .. key:gsub("[^%w_.-]", "_") .. ".lua" end

-- Files as an older build wrote them: everything inline in the library
-- file, the chapter list in its own.
local N = 40
for i = 1, N do
    local key = "mangadex:m" .. i
    local chapters = {}
    for c = 1, 30 do chapters[c] = { id = "c" .. c, title = "Chapter " .. c, number = c, scanlator = c % 2 == 0 and "B" or "A" } end
    local entry = { source = "mangadex", manga = { id = "m" .. i, title = "Manga " .. i }, favorite = true,
        downloads = {}, read = { c1 = true, c2 = true }, fetched = {},
        mihon = { source_name = "MangaDex", url = "/m" .. i, version = 3, synced = true,
            fp = string.rep("f", 40), unknown_hex = { string.rep("ab", 200) },
            chapter_meta = { c1 = { fp = "x1", version = 2 }, c2 = { fp = "x2" } },
            history = { c1 = { last_read = 1700000000 + i } } } }
    if i == 2 then entry.mihon.excluded_scanlators = { "B" } end
    local f = assert(io.open(entry_path(key), "wb")); f:write("return " .. dump({ key = key, entry = entry }) .. "\n"); f:close()
    f = assert(io.open(chapter_path(key), "wb")); f:write("return " .. dump(chapters) .. "\n"); f:close()
end
local before_text = read_file(entry_path("mangadex:m1"))
local before_chapters = read_file(chapter_path("mangadex:m1"))

app:loadLibrary()
app:loadChapterFiles()
local e1 = app.library["mangadex:m1"]
check(e1 and e1.manga.title == "Manga 1", "old files load")

-- Nothing large is held.
for key in pairs(app.library) do check(type(app.entry_saved[key]) == "number", "a hash, not the text, for " .. key); break end
check(rawget(e1, "chapters") == nil, "the chapter list is not in the entry")
check(rawget(e1.mihon, "chapter_meta") == nil and rawget(e1.mihon, "unknown_hex") == nil
    and rawget(e1.mihon, "history") == nil and rawget(e1.mihon, "fp") == nil, "Mihon's large data is not in memory")
check(e1.mihon.source_name == "MangaDex" and e1.mihon.url == "/m1" and e1.mihon.synced == true, "its small fields are")
check(app.store.loads == 0, "no chapter file was read at start")

-- Reading brings them back, whole.
check(e1.mihon.chapter_meta.c1.fp == "x1" and e1.mihon.chapter_meta.c1.version == 2, "chapter_meta from the file")
check(e1.mihon.history.c1.last_read == 1700000001 and #e1.mihon.unknown_hex[1] == 400 and #e1.mihon.fp == 40, "the rest too")
check(#e1.chapters == 30 and e1.chapters[30].id == "c30", "the chapter list from its file")
check(app.store.loads == 1 and e1.chapters == e1.chapters and app.store.loads == 1, "read once, then kept")

-- Counts: right, and counted once per manga.
local e2 = app.library["mangadex:m2"]
check(app:unreadCount(e1) == 28 and app:readCount(e1) == 2, "unread and read counts")
check(app:unreadCount(e2) == 14, "a hidden scanlator's chapters are not unread: " .. app:unreadCount(e2))
local loads = app.store.loads
for _ = 1, 3 do
    for _, entry in pairs(app.library) do app:unreadCount(entry); app:readCount(entry) end
end
check(app.store.loads <= N + 1, "each list is read once for the counts, not at every repaint: " .. app.store.loads - loads)
check(not app.store.keep_all, "counting does not make every list stay")
local held = 0
for _ in pairs(app.store.lists) do held = held + 1 end
check(held <= Store.MAX_LISTS, "at most " .. Store.MAX_LISTS .. " lists are held: " .. held)
app:markRead(e1, { "c3" }, true)
check(app:unreadCount(e1) == 27 and app:readCount(e1) == 3, "a chapter marked read is counted")
app:setScanlatorShown(e1, "B", false)
check(app:unreadCount(e1) == 13, "a scanlator hidden is counted: " .. app:unreadCount(e1))
app:setScanlatorShown(e1, "B", true)
local e3 = app.library["mangadex:m3"]
e3.read = {}
check(app:readCount(e3) == 0, "no read marks: zero without the list")

-- Saving a change keeps everything the file had (the parts memory dropped
-- come back from the file for the write), and nothing is written twice.
app:flush()
local saved = old_load(entry_path("mangadex:m1"))
check(saved.entry.read.c3 == true, "the change is in the file")
check(saved.entry.mihon.chapter_meta.c1.fp == "x1" and saved.entry.mihon.history.c1.last_read == 1700000001
    and #saved.entry.mihon.unknown_hex[1] == 400 and saved.entry.mihon.fp == string.rep("f", 40),
    "Mihon's data is still in the file")
check(saved.entry.chapters == nil and read_file(chapter_path("mangadex:m1")) == before_chapters,
    "the chapter file was not touched")
check(rawget(e1.mihon, "chapter_meta") == nil, "dropped from memory again after the write")
app:save() -- unknown change: every manga is looked at
app:flush()
check(old_load(entry_path("mangadex:m7")).entry.mihon.chapter_meta.c2.fp == "x2", "a save of everything loses nothing")
-- The same content gives the same text, however the tables were filled:
-- a second look at everything writes no file.
local text5, inode5 = read_file(entry_path("mangadex:m5")), lfs.attributes(entry_path("mangadex:m5"), "ino")
local e5 = app.library["mangadex:m5"]
check(e5.mihon.history.c1 ~= nil, "(its Mihon data was read and dropped in between)")
e5.read.zz = true; e5.read.zz = nil -- a table touched, with the same content
app:save()
app:flush()
check(read_file(entry_path("mangadex:m5")) == text5 and lfs.attributes(entry_path("mangadex:m5"), "ino") == inode5,
    "an unchanged manga is not written again")
do
    local a, b = { x = 1, y = { 3, 2, 1 }, [1] = "one", [10] = true }, {}
    b[10] = true; b.y = { 3, 2, 1 }; b[1] = "one"; b.x = 1
    check(Store.dump(a) == Store.dump(b), "the text does not depend on the order of filling")
    local back = assert(loadstring("return " .. Store.dump({ s = "a\"b\nc", n = 1700000000, f = 0.5, t = { false } })))()
    check(back.s == "a\"b\nc" and back.n == 1700000000 and back.f == 0.5 and back.t[1] == false, "and reads back as it was")
end

-- A change inside the large data (a sync's bookkeeping) is saved.
e1.mihon.chapter_meta.c9 = { fp = "new" }
e1.mihon.fp = "changed"
app:save(e1)
app:flush()
saved = old_load(entry_path("mangadex:m1"))
check(saved.entry.mihon.chapter_meta.c9.fp == "new" and saved.entry.mihon.chapter_meta.c1.fp == "x1"
    and saved.entry.mihon.fp == "changed", "changed Mihon data is written, with what was there")

-- The manga's file cannot be read when a change is to be saved (a card
-- error): it is not overwritten with less than it holds, and the save is
-- tried again.
do
    local e8 = app.library["mangadex:m8"]
    local path = entry_path("mangadex:m8")
    local good = read_file(path)
    local f = assert(io.open(path, "wb")); f:write("return { key = "); f:close() -- cut off
    app:markRead(e8, { "c5" }, true)
    app:flush()
    check(read_file(path) == "return { key = " and app.unsaved_keys and app.unsaved_keys["mangadex:m8"],
        "an unreadable file is left alone and the save is pending")
    f = assert(io.open(path, "wb")); f:write(good); f:close()
    app:flush()
    local back = old_load(path)
    check(back.entry.read.c5 == true and back.entry.mihon.chapter_meta.c1.fp == "x1" and not app.unsaved_keys,
        "saved whole once the file can be read again")
end

-- A new chapter list (a refresh): held until written, then in its file.
local fresh = { { id = "c1", title = "Chapter 1", number = 1 }, { id = "n2", title = "New", number = 2 } }
e1.chapters = fresh
check(e1.chapters == fresh and app:unreadCount(e1) == 1, "the new list is the manga's list at once")
app:save(e1)
app:flush()
local on_disk = old_load(chapter_path("mangadex:m1"))
check(#on_disk == 2 and on_disk[2].id == "n2", "and in its file after the save")
app.store:dropLists()
check(#e1.chapters == 2 and e1.chapters[2].title == "New", "read back from the file when memory was freed")

-- A new manga works as before and is saved in the same two files.
local new = app:entry("mangadex", { id = "new", title = "New manga" })
new.chapters = { { id = "a", number = 1 } }
new.mihon = { source_name = "MangaDex", chapter_meta = { a = { fp = "z" } } }
app:setFavorite(new, true)
app:flush()
check(old_load(entry_path("mangadex:new")).entry.mihon.chapter_meta.a.fp == "z"
    and old_load(chapter_path("mangadex:new"))[1].id == "a", "a new manga's files")
check(rawget(new, "chapters") == nil and #new.chapters == 1 and new.mihon.chapter_meta.a.fp == "z",
    "and it is kept small like the others")

-- What a sync's background task works on: plain tables with everything.
app:warmLibrary()
local plain = app.library["mangadex:m4"]
check(getmetatable(plain) == nil and getmetatable(plain.mihon) == nil, "plain tables")
check(#rawget(plain, "chapters") == 30 and rawget(plain.mihon, "chapter_meta").c1.fp == "x1", "holding everything")
local buffer = require("string.buffer")
local copy = buffer.decode(buffer.encode(plain))
check(#copy.chapters == 30 and copy.mihon.history.c1.last_read == 1700000004, "which survives the way back to the UI process")
app:coolLibrary()
check(rawget(plain, "chapters") == nil and rawget(plain.mihon, "chapter_meta") == nil and #plain.chapters == 30,
    "small again afterwards")
held = 0
for _ in pairs(app.store.lists) do held = held + 1 end
check(held <= Store.MAX_LISTS and not app.store.keep_all, "and the lists it read are not all kept: " .. held)
-- A screen that walks every list (sorting by chapter count) keeps them, so
-- it does not read every file at each repaint, until memory is short.
Store.BURST_LOADS = 20
app.store:dropLists()
loads = app.store.loads
for _ = 1, 2 do for _, entry in pairs(app.library) do local _ = #(entry.chapters or {}) end end
check(app.store.keep_all and app.store.loads - loads <= N + 1, "every list read once for two walks: " .. app.store.loads - loads)
app.store:dropLists()
check(next(app.store.lists) == nil and not app.store.keep_all, "freed when memory is short")

-- Removing a manga removes both files.
app.library["mangadex:m6"] = nil
app.dirty_keys = { ["mangadex:m6"] = true }
app:flush()
check(lfs.attributes(entry_path("mangadex:m6"), "mode") == nil and lfs.attributes(chapter_path("mangadex:m6"), "mode") == nil,
    "a removed manga's files are gone")

-- An older build (every list in memory) reads what this one wrote.
package.loaded["mangalibrary.app_instance"] = nil
local App = dofile(root .. "/plugins/mangalibrary.koplugin/app.lua")
App.LAZY_CHAPTERS = false
local old = setmetatable({ settings = app.settings, stack = {} }, App)
old:loadLibrary()
old:loadChapterFiles()
local o1 = old.library["mangadex:m1"]
check(#rawget(o1, "chapters") == 2 and o1.read.c3 and o1.mihon.chapter_meta.c9.fp == "new", "lists held in memory still work")
-- A task that could not start: memory.lua tells the reader once, the
-- screens' own messages about it are not shown on top.
do
    local shown = #(app.recent_messages or {})
    app:message("Sync failed: Could not start background task (fork failed: Cannot allocate memory)")
    app:toast("Could not start background task (fork failed: Cannot allocate memory)")
    check(#(app.recent_messages or {}) == shown, "a start failure is not shown by each screen")
    app:message("Download failed: HTTP 500")
    check(#app.recent_messages == shown + 1, "other messages are")
end
print("library_memory: " .. checks .. " checks passed")
