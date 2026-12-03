-- A restored Mihon backup sets the SyncYomi server it carries, but only when
-- this device has none. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local TMP = "/tmp/mangalibrary-restore-syncyomi-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
local Backup = dofile(app.HERE .. "ui/backup.lua")
local said = {}
local screen = setmetatable({ app = app, say = function(_, t) said[#said + 1] = t end }, { __index = Backup })

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end

screen:applySyncyomi({})
check(app.settings:readSetting("syncyomi") == nil, "nothing in the backup, nothing set")
screen:applySyncyomi({ syncyomi = { url = "https://sync.example.test", api_key = "k-1" } })
local cfg = app.settings:readSetting("syncyomi")
check(cfg and cfg.url == "https://sync.example.test" and cfg.api_key == "k-1", "the backup's server is set")
check(#said == 1 and not said[1]:find("k-1", 1, true), "reported, without the key")
screen:applySyncyomi({ syncyomi = { url = "https://other.example.test", api_key = "k-2" } })
cfg = app.settings:readSetting("syncyomi")
check(cfg.url == "https://sync.example.test" and cfg.api_key == "k-1", "an existing server is never replaced")
print("restore_syncyomi: " .. checks .. " checks passed")
os.exit(0)
