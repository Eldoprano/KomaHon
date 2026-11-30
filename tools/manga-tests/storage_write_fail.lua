-- A write that fails (storage full) never replaces a manga's good file, and
-- the change is written once the storage works again.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-writefail-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
local sdir = DataStorage:getSettingsDir()
os.remove(sdir .. "/mangalibrary.lua"); os.remove(sdir .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. sdir .. "/mangalibrary-chapters' '" .. sdir .. "/mangalibrary-library'")
local lfs = require("libs/libkoreader-lfs")
local App = dofile(root .. "/plugins/mangalibrary.koplugin/app.lua")
package.loaded["mangalibrary.app_instance"] = nil
local app = App.get()
app.settings:saveSetting("download_dir", tmp .. "/Manga")
app.toast = function() end
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end

local function load_dir()
    local out, parts = {}, 0
    for name in lfs.dir(app:libraryDir()) do
        if name:match("%.part$") then parts = parts + 1 end
        if name:match("^%x+%.lua$") then
            local fn = loadfile(app:libraryDir() .. "/" .. name)
            local ok, rec = pcall(fn or error)
            out[#out + 1] = ok and type(rec) == "table" and rec or { broken = name }
        end
    end
    return out, parts
end

local entry = app:entry("mangadex", { id = "m1", title = "One" })
app:setFavorite(entry, true)
entry.chapters = { { id = "c1", number = 1 }, { id = "c2", number = 2 } }
entry.read = { c1 = true }
app:flush()
local files = load_dir()
check(#files == 1 and files[1].entry and files[1].entry.read.c1 == true, "the manga is on disk")

-- The storage fills up: half the text gets out, close() reports the error
-- (what a real full disk does with a small file).
local real_open = io.open
local failing = true
io.open = function(path, mode)
    if failing and type(path) == "string" and path:match("%.part$") and mode == "wb" then
        local f = real_open(path, mode)
        if not f then return nil, "cannot open" end
        return {
            write = function(_, text) f:write(text:sub(1, math.floor(#text / 2))); return true end,
            close = function() f:close(); return nil, "No space left on device", 28 end,
        }
    end
    return real_open(path, mode)
end
app:markRead(entry, { "c2" }, true)
entry.chapters = { { id = "c1", number = 1 }, { id = "c2", number = 2 }, { id = "c3", number = 3 } }
app:flush()
local parts
files, parts = load_dir()
check(#files == 1 and files[1].entry, "the manga's file still loads after a failed write")
check(files[1].entry.read.c1 == true and files[1].entry.read.c2 == nil, "and holds what was saved before")
check(parts == 0, "no cut-off .part file is left behind")
check(app.unsaved_keys and app.unsaved_keys["mangadex:m1"], "the manga is remembered as not saved")
local cfn = loadfile(app:chapterDir() .. "/mangadex_m1.lua")
check(cfn and #cfn() == 2, "the chapter list file is the old, complete one")

-- A start in that state would still find the manga.
package.loaded["mangalibrary.app_instance"] = nil
io.open = real_open
local again = App.get()
check(again.library["mangadex:m1"] and again.library["mangadex:m1"].favorite, "a restart keeps the manga in the library")
check(#(again.library["mangadex:m1"].chapters or {}) == 2, "with its chapters")
package.loaded["mangalibrary.app_instance"] = app

-- Still full at the next save of another manga: it is tried again, and
-- stays pending.
failing = true
io.open = function(path, mode)
    if failing and type(path) == "string" and path:match("%.part$") and mode == "wb" then
        return nil, "No space left on device"
    end
    return real_open(path, mode)
end
local other = app:entry("mangadex", { id = "m2", title = "Two" })
app:setFavorite(other, true)
app:flush()
check(app.unsaved_keys["mangadex:m1"] and app.unsaved_keys["mangadex:m2"], "both wait for the storage")

-- Space again: the next flush writes everything that was pending.
failing = false
app:flush()
check(app.unsaved_keys == nil, "nothing is pending once the write worked")
files = load_dir()
check(#files == 2, "both manga are on disk")
local by_key = {}
for _, rec in ipairs(files) do by_key[rec.key or "?"] = rec.entry end
check(by_key["mangadex:m1"] and by_key["mangadex:m1"].read.c2 == true, "the read mark made while the storage was full is saved")
cfn = loadfile(app:chapterDir() .. "/mangadex_m1.lua")
check(cfn and #cfn() == 3, "and so is the new chapter list")
io.open = real_open

-- The coalesced (sliced) save retries too, and tells the reader once.
local toasts = 0
app.toast = function() toasts = toasts + 1 end
failing = true
io.open = function(path, mode)
    if failing and type(path) == "string" and path:match("%.part$") and mode == "wb" then
        return nil, "No space left on device"
    end
    return real_open(path, mode)
end
app:markRead(entry, { "c3" }, true)
app:_flushSlice()
check(app.unsaved_keys and app.unsaved_keys["mangadex:m1"] and toasts == 1, "a failed background save is reported")
app:saveSettings(); app:_flushSlice()
check(toasts == 1, "only once")
failing = false
app:saveSettings(); app:_flushSlice()
check(app.unsaved_keys == nil, "the background save writes it when it can")
io.open = real_open
files = load_dir()
by_key = {}
for _, rec in ipairs(files) do by_key[rec.key or "?"] = rec.entry end
check(by_key["mangadex:m1"].read.c3 == true, "the mark is on disk")

-- An older library kept inside the settings file leaves it only when every
-- manga has its own file.
app.settings.data.library = app.library
failing = true
io.open = function(path, mode)
    if failing and type(path) == "string" and path:match("mangalibrary%-library/.*%.part$") and mode == "wb" then
        return nil, "No space left on device"
    end
    return real_open(path, mode)
end
app:markRead(entry, { "c1" }, false)
app:save()
app:flush()
check(app.settings.data.library ~= nil, "the settings file keeps the library while manga files cannot be written")
failing = false
app:save(); app:flush()
check(app.settings.data.library == nil, "and drops it once they are")
io.open = real_open

os.execute("rm -rf " .. tmp)
print("storage_write_fail: " .. checks .. " checks passed")
