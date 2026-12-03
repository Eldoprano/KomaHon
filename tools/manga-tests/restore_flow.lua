-- Restore flow: tracker logins of the backup, source names, Mihon's merged
-- source, the confirm dialog closing before its answer runs, download
-- progress, the extension picker. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local TMP = "/tmp/mangalibrary-restore-flow-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local UIManager = require("ui/uimanager")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.downloadDir = function() return TMP .. "/downloads" end
app.message = function() end
local Backup = dofile(app.HERE .. "backup.lua")
local PB = Backup.PB
local PhoneBackup = dofile(app.HERE .. "phonebackup.lua")
local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end

-- The question closes before its answer runs.
local order = {}
local box = app:confirm("Turn on Wi-Fi?", "Turn on", function() order[#order + 1] = "answer" end)
local real_close = UIManager.close
UIManager.close = function(um, w, ...) if w == box then order[#order + 1] = "closed" end return real_close(um, w, ...) end
box.ok_callback()
UIManager.close = real_close
check(order[1] == "closed" and order[2] == "answer", "confirm closes before the answer runs")

-- Merged source and names.
check(app:isMergedSource("suwayomi:6969") and app:isMergedSource("mihon:5", { source_name = "MergedSource" })
    and not app:isMergedSource("suwayomi:4621"), "merged source recognized")
check(app:sourceName("suwayomi:6969"):find("Merged source", 1, true), "merged source label")
check(app:sourceName("suwayomi:1234567894621", true) == "Source 4621", "unknown source keeps the short id: " .. tostring(app:sourceName("suwayomi:1234567894621", true)))
app:rememberSourceNamesFrom({ ["1234567894621"] = "Remembered", ["77"] = "6969", ["6969"] = "MergedSource" })
check(app:sourceName("suwayomi:1234567894621", true) == "Remembered" and app:sourceName("mihon:1234567894621", true) == "Remembered",
    "a name from a backup is remembered")
check(app:sourceName("suwayomi:77", true) == "Source 77" or app:sourceName("suwayomi:77", true):find("77", 1, true), "a number as name is not used")

-- Tracker logins and a source name from a Mihon backup restore.
local now = os.time()
local prefs = { app = {
    { key = "__PRIVATE_pref_mangasync_username_2", type = "string", value = "424242" },
    { key = "__PRIVATE_pref_mangasync_password_2", type = "string", value = "ALTOKEN-xyz" },
    { key = "__PRIVATE_pref_mangasync_displayname_2", type = "string", value = "reader" },
    { key = "__PRIVATE_track_token_2", type = "string", value = '{"access_token":"ALTOKEN-xyz","expires":' .. ((now + 86400) * 1000) .. '}' },
} }
local function write_backup(with_tokens)
    local spec = {
        backupManga = { { source = "1234567894621", url = "/t/1", title = "Tracked", favorite = true,
            tracking = { { syncId = 2, libraryId = 5, title = "Tracked", mediaId = 5 } } } },
        backupSources = { { sourceId = "1234567894621", name = "Named Source" } },
    }
    if with_tokens then spec[PB.UNKNOWN] = Backup.preferenceRecords(prefs) end
    local path = TMP .. "/b" .. (with_tokens and "1" or "0") .. ".tachibk"
    Backup.write(path, spec)
    return path
end
local bs = app:open("backup", { mode = "restore" })
bs:restore(write_backup(false))
check(table.concat(bs.log, "\n"):find("Trackers: log in under Tracking.", 1, true), "tracked manga, no logins: one hint")
check(not app.settings:readSetting("trackers"), "no login invented")
app:pop()
for k in pairs(app.library) do app.library[k] = nil end
bs = app:open("backup", { mode = "restore" })
bs:restore(write_backup(true))
local log = table.concat(bs.log, "\n")
local creds = app.settings:readSetting("trackers") or {}
check(creds.anilist and creds.anilist.token == "ALTOKEN-xyz", "the backup's tracker login is applied")
check(log:find("Logged in: AniList", 1, true) and not log:find("ALTOKEN", 1, true) and not log:find("log in under Tracking", 1, true), "log names the tracker, no secret, no hint")
check(app:sourceName("suwayomi:1234567894621", true) == "Named Source", "source name of the backup is used")
app:pop()

-- Download progress of the phone backup.
local out = TMP .. "/dl.tachibk"
check(select(1, PhoneBackup.progress(out, 2048)) == "Starting…", "no file yet")
local f = io.open(out .. ".part", "wb"); f:write(string.rep("x", 512)); f:close()
local text, frac = PhoneBackup.progress(out, 2048)
check(text:find("Downloading", 1, true) and text:find("of 2 KB", 1, true) and frac == 0.25, "download percent: " .. text)
f = io.open(out .. ".enc", "wb"); f:write(string.rep("x", 1016)); f:close()
f = io.open(out, "wb"); f:write(string.rep("x", 500)); f:close()
text, frac = PhoneBackup.progress(out, 2048)
check(text == "Decrypting…" and frac == 0.5, "decrypt percent")

-- The extension picker: unchecked ones are not installed; others listed with counts.
local installed = {}
local finished
local pick = app:open("ext_install", { items = { { name = "A", count = 2 }, { name = "B", count = 1 } },
    missing = { { name = "Nowhere", count = 4 } },
    install = function(item, cb) installed[#installed + 1] = item.name; cb(nil) end,
    on_finish = function(n, failed) finished = n end })
pick.checked[2] = false
pick:refresh()
check(pick:selected()[1] == 1 and #pick:selected() == 1, "one selected")
pick:run()
check(#installed == 1 and installed[1] == "A" and pick.phase == "done" and pick.installed == 1, "only the checked one installed")
pick:leave()
check(finished == 1, "finish reported once")

print("restore_flow: " .. count .. " checks passed")
os.exit(0)
