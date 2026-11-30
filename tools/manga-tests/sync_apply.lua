-- A sync works on a copy of the library taken when it starts (a forked
-- process). What the reader does while it runs must survive its result.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-syncapply-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
local sdir = DataStorage:getSettingsDir()
os.remove(sdir .. "/mangalibrary.lua"); os.remove(sdir .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. sdir .. "/mangalibrary-chapters' '" .. sdir .. "/mangalibrary-library'")
local buffer = require("string.buffer")
local App = dofile(root .. "/plugins/mangalibrary.koplugin/app.lua")
local app = App.get()
app.settings:saveSetting("download_dir", tmp .. "/Manga")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end

local function chapters(n)
    local list = {}
    for i = 1, n do list[i] = { id = "c" .. i, number = i, title = "Chapter " .. i } end
    return list
end
local function add(id)
    local entry = app:entry("mangadex", { id = id, title = "Manga " .. id })
    app:setFavorite(entry, true)
    entry.chapters = chapters(5)
    entry.read = { c1 = true, c2 = true }
    entry.bookmarks = {}
    entry.categories = { "Reading" }
    entry.trackers = { anilist = { remote_id = 7, progress = 2, status = "reading" } }
    entry.mihon = { version = 3, chapter_meta = {} }
    return entry
end
local a, b = add("a"), add("b")
local key_a, key_b = "mangadex:a", "mangadex:b"

-- What App:syncNow does around the job, with the job's side played here:
-- `child` is the copy the forked process works on.
local function start_sync()
    local before = {}
    for k, e in pairs(app.library) do
        local read = {}
        for id, v in pairs(e.read or {}) do if v then read[id] = true end end
        before[k] = read
    end
    local child = buffer.decode(buffer.encode(app.library))
    return before, child, App.syncSnapshot(child)
end
local function finish_sync(before, child, snap)
    local result = buffer.decode(buffer.encode(App.syncDiff(child, snap)))
    return app:applySynced(before, result.changed,
        { removed = result.removed, same_chapters = result.same_chapters, fields = result.fields })
end

-- 1. The usual sync after reading: it stamps the manga (its sync version)
-- and brings one read mark from the phone. Meanwhile, on this device: the
-- tracker update finishes, a chapter is bookmarked, the category changes,
-- the chapter list is refreshed and a chapter is marked unread.
local before, child, snap = start_sync()
child[key_a].mihon.version = 4
child[key_a].mihon.chapter_meta.c3 = { version = 1 }
child[key_a].read.c3 = true
a.trackers.anilist.progress = 3
a.bookmarks.c4 = true
a.categories = { "Finished" }
local refreshed = chapters(6)
a.chapters = refreshed
a.fetched.c6 = 123
a.read.c5 = true
local touched = finish_sync(before, child, snap)
check(#touched == 1 and touched[1] == key_a, "only the manga the sync changed is touched")
check(a.mihon.version == 4 and a.mihon.chapter_meta.c3, "the sync's own changes arrive")
check(a.read.c3 and a.read.c1 and a.read.c5, "read marks: the phone's and the one made meanwhile")
check(a.trackers.anilist.progress == 3, "tracker progress updated during the sync is kept")
check(a.bookmarks.c4 == true, "a bookmark set during the sync is kept")
check(#a.categories == 1 and a.categories[1] == "Finished", "a category change during the sync is kept")
check(a.chapters == refreshed and #a.chapters == 6, "a chapter list refreshed during the sync is kept")
check(a.fetched.c6 == 123, "with its update time")
check(app.library[key_a] == a, "the entry object stays")

-- 2. A sync that does not touch read marks leaves an "unread" made meanwhile.
before, child, snap = start_sync()
child[key_a].mihon.version = 5
a.read.c1 = nil
finish_sync(before, child, snap)
check(a.read.c1 == nil and a.read.c2, "a chapter marked unread during the sync stays unread")

-- 3. The sync does change a field that also changed here: the sync wins
-- (as before), other fields still stay.
before, child, snap = start_sync()
child[key_b].categories = { "From phone" }
child[key_b].trackers.anilist.progress = 9
child[key_b].manga.title = "Renamed on the phone"
b.bookmarks.c1 = true
b.categories = { "Local" }
finish_sync(before, child, snap)
check(b.categories[1] == "From phone" and b.trackers.anilist.progress == 9
    and b.manga.title == "Renamed on the phone", "fields the sync changed are taken over")
check(b.bookmarks.c1 == true, "the others keep what happened here")

-- 4. A field the sync removed is removed; one added here meanwhile stays.
before, child, snap = start_sync()
child[key_b].viewer_hint = nil
child[key_b].categories = nil
b.new_chapters = { c5 = 1 }
finish_sync(before, child, snap)
check(b.categories == nil, "a field the sync dropped is dropped")
check(b.new_chapters and b.new_chapters.c5 == 1, "a field added here during the sync stays")

-- 5. New and removed manga still work, and a sync with nothing to say
-- touches nothing.
before, child, snap = start_sync()
child["mangadex:new"] = { source = "mangadex", manga = { id = "new", title = "New" }, favorite = true, read = {} }
child[key_b] = nil
touched = finish_sync(before, child, snap)
check(app.library["mangadex:new"] and app.library["mangadex:new"].favorite, "a manga from the server is added")
check(app.library[key_b] == nil and #touched == 2, "a manga removed on the server is removed")
before, child, snap = start_sync()
touched = finish_sync(before, child, snap)
check(#touched == 0, "an idle sync touches nothing")

-- 6. Callers that do not say which fields changed get the whole entry.
local incoming = buffer.decode(buffer.encode(a))
incoming.trackers.anilist.progress = 1
app:applySynced({ [key_a] = {} }, { [key_a] = incoming })
check(a.trackers.anilist.progress == 1, "without a field list every synced field is applied")

os.execute("rm -rf " .. tmp)
print("sync_apply: " .. checks .. " checks passed")
