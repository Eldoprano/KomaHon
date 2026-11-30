-- A start with an interrupted download in the queue must not leave a copy
-- of the library in the settings file: the start after it would load that
-- copy and undo everything read in between.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-stale-library-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local sdir = DataStorage:getSettingsDir()
os.remove(sdir .. "/mangalibrary.lua"); os.remove(sdir .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. sdir .. "/mangalibrary-chapters' '" .. sdir .. "/mangalibrary-library'")
local App = dofile(root .. "/plugins/mangalibrary.koplugin/app.lua")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
local function start()
    package.loaded["mangalibrary.app_instance"] = nil
    local app = App.get()
    app.queue._schedule = function() end
    return app
end
local function on_disk() return LuaSettings:open(sdir .. "/mangalibrary.lua").data end
local KEY = "mangadex:m1"

-- Session 1: a manga, one chapter read, and a download that is running
-- when the device goes down.
local app = start()
app.settings:saveSetting("download_dir", tmp .. "/Manga")
local entry = app:entry("mangadex", { id = "m1", title = "One" })
app:setFavorite(entry, true)
entry.chapters = { { id = "c1", number = 1 }, { id = "c2", number = 2 }, { id = "c3", number = 3 } }
app:markRead(entry, { "c1" }, true)
app:recordHistory(entry, "c1", 4)
app.settings:saveSetting("download_queue", { { id = "job-1", status = "downloading", source_id = "mangadex",
    manga = { id = "m1", title = "One" }, chapter = { id = "c3", number = 3 }, done = 2, total = 9 } })
app:flush()
check(on_disk().library == nil, "the settings file holds no library")

-- Session 2: starts offline, the reader reads a chapter, nothing else.
app = start()
check(app.queue.items[1] and app.queue.items[1].status == "queued", "the interrupted download waits to resume")
check(on_disk().library == nil, "resuming it at start-up writes no library copy into the settings file")
entry = app.library[KEY]
app:markRead(entry, { "c2" }, true)
app:recordHistory(entry, "c2", 7)
app:flush()
check(on_disk().library == nil, "nor does the save after reading")

-- Session 3: what was read in session 2 is there.
app = start()
entry = app.library[KEY]
check(entry and entry.read.c2 == true and entry.history.chapter_id == "c2" and entry.last_page.c2 == 7,
    "the next start has what was read")

-- A device already in that state (written by an older build): the settings
-- file carries an old copy next to newer per-manga files.
app.settings.data.library = { [KEY] = { source = "mangadex", favorite = true,
    manga = { id = "m1", title = "One" }, read = { c1 = true }, downloads = {}, fetched = {},
    history = { chapter_id = "c1", time = 1, page = 4 },
    chapters = { { id = "c1", number = 1 } } },
    ["mangadex:only-in-copy"] = { source = "mangadex", favorite = true,
        manga = { id = "only-in-copy", title = "Never got its own file" }, read = { z = true }, downloads = {}, fetched = {} } }
app.settings:flush()
check(on_disk().library ~= nil, "(the stale copy is in the settings file)")
app = start()
entry = app.library[KEY]
check(entry and entry.read.c2 == true and entry.history.chapter_id == "c2", "the per-manga files win over a stale copy")
check(#entry.chapters == 3, "chapter lists too")
check(app.library["mangadex:only-in-copy"] and app.library["mangadex:only-in-copy"].read.z,
    "a manga that only the copy has is kept")
app:flush()
check(on_disk().library == nil, "and the copy is removed")
app = start()
check(app.library["mangadex:only-in-copy"] and app.library[KEY].read.c2, "both are there at the next start")

-- A library from before per-manga files (no files yet) is still moved out.
os.execute("rm -rf '" .. sdir .. "/mangalibrary-chapters' '" .. sdir .. "/mangalibrary-library'")
app.settings.data.library = { ["mangadex:old"] = { source = "mangadex", favorite = true,
    manga = { id = "old", title = "From an old version" }, read = { x = true }, downloads = {}, fetched = {} } }
app.settings.data.model_version = 2
app.settings:flush()
app = start()
check(app.library["mangadex:old"] and app.library["mangadex:old"].read.x, "an old-format library is still loaded")
app:flush()
check(on_disk().library == nil, "and moved to its own files")
app = start()
check(app.library["mangadex:old"] and app.library["mangadex:old"].favorite, "where the next start finds it")

-- Leaving the app with a download running saves it as waiting.
app.queue.items = { { id = "job-2", status = "downloading", source_id = "mangadex",
    manga = { id = "old" }, chapter = { id = "c9", number = 9 } } }
app.queue.worker = { item = app.queue.items[1], pid = -1 }
local ffiutil = require("ffi/util")
local real_term = ffiutil.terminateSubProcess
ffiutil.terminateSubProcess = function() end
local UIManager = require("ui/uimanager")
local real_quit = UIManager.quit
UIManager.quit = function() end
app.queue.hasPending = function() return false end
local ok, err = pcall(app.exitToSystem, app)
UIManager.quit, ffiutil.terminateSubProcess = real_quit, real_term
app.queue.worker = nil
check(ok, "exit ran: " .. tostring(err))
local saved = on_disk().download_queue
check(saved and saved[1] and saved[1].status == "queued", "exit writes the running download as waiting, got "
    .. tostring(saved and saved[1] and saved[1].status))

os.execute("rm -rf " .. tmp)
print("storage_stale_library: " .. checks .. " checks passed")
