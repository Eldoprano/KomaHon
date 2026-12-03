-- Downloads and storage page (ui/options.lua KINDS.storage, storage.lua):
-- the device and SD card with their free space, an SD card only while it is
-- mounted, picking a place changes only where new downloads go, and a
-- folder of one's own. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-storage-ui-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/onboard " .. TMP .. "/sd")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end

local Storage = dofile(root .. "/plugins/mangalibrary.koplugin/storage.lua")
check(Storage == dofile(root .. "/plugins/mangalibrary.koplugin/storage.lua"), "one shared storage module")
check(Storage.size(1536 * 1024 ^ 2) == "1.5 GB" and Storage.size(300 * 1024 ^ 2) == "300 MB", "sizes")
local space = Storage.space(TMP .. "/onboard/Manga/not/yet")
check(space and space.total > 0 and space.free >= 0, "free space of a folder that does not exist yet")

local card_in = false
Storage.candidates = function()
    return { { id = "device", label = "Device", root = TMP .. "/onboard", folder = TMP .. "/onboard/Manga" },
             { id = "sd", label = "SD card", root = TMP .. "/sd", folder = TMP .. "/sd/Manga", card = true } }
end
Storage.mounts = function() return card_in and { [TMP .. "/sd"] = true } or {} end
app.settings:saveSetting("download_dir", TMP .. "/onboard/Manga")

local messages = {}
app.message = function(_, text) messages[#messages + 1] = text end
local function titles(screen)
    local out = {}
    for _, r in ipairs(screen.rows or {}) do out[#out + 1] = r.title or ("[" .. tostring(r.header) .. "]") end
    return table.concat(out, " | ")
end
local function row(screen, title)
    for _, r in ipairs(screen.rows or {}) do if r.title == title then return r end end
end

-- No card: only the device, and a note that none was found.
app:showTab("more")
app:open("options", { kind = "storage" })
local s = app:top()
check(row(s, "Device") and not row(s, "SD card"), "no card: only the device (" .. titles(s) .. ")")
check(row(s, "Device").radio() and row(s, "Device").subtitle:find(" free of ", 1, true), "device is picked and shows free space")
check(row(s, "No SD card found"), "says no SD card was found")
check(row(s, "Other folder…"), "other folder row")
app:pop()

-- Card in: picking it moves only new downloads.
card_in = true
app:open("options", { kind = "storage" })
s = app:top()
local sd = row(s, "SD card")
check(sd and not sd.radio() and sd.subtitle:find(TMP .. "/sd/Manga", 1, true), "card in: SD card listed with its folder")
check(not row(s, "No SD card found"), "no 'not found' note with a card in")
sd.cb()
check(app:downloadDir() == TMP .. "/sd/Manga", "SD card picked: new downloads go there")
check(app.settings:readSetting("download_dir") == TMP .. "/sd/Manga", "setting saved (nothing downloaded: no move offered)")
s = app:top()
check(row(s, "SD card").radio() and not row(s, "Device").radio(), "SD card now ticked")
local before = #messages
row(s, "SD card").cb()
check(#messages == before, "picking the current place again does nothing")

-- A folder of one's own.
app.input = function(_, _, _, cb) cb("relative/path") end
row(app:top(), "Other folder…").cb()
check(app:downloadDir() == TMP .. "/sd/Manga" and messages[#messages]:find("absolute path", 1, true), "relative path refused")
app.input = function(_, _, _, cb) cb(" " .. TMP .. "/elsewhere/ ") end
row(app:top(), "Other folder…").cb()
check(app:downloadDir() == TMP .. "/elsewhere", "own folder saved, trimmed")
s = app:top()
check(not row(s, "Device").radio() and not row(s, "SD card").radio(), "neither place ticked for an own folder")
check(row(s, TMP .. "/elsewhere") and row(s, TMP .. "/elsewhere").subtitle:find(" free of ", 1, true), "own folder shows its free space")
app:pop()

-- Reachable from Settings; Data and storage no longer lists it.
for _, kind in ipairs({ "settings" }) do
    app:open("options", { kind = kind })
    local r = row(app:top(), "Downloads and storage")
    check(r and r.subtitle:find(TMP .. "/elsewhere", 1, true) and r.subtitle:find(" free of ", 1, true),
        kind .. " page links to it with folder and free space")
    r.cb()
    check(app:top().kind == "storage", kind .. " row opens the storage page")
    app:pop(); app:pop()
end

app:open("options", { kind = "data" })
check(not row(app:top(), "Downloads and storage") and not row(app:top(), "Clean up storage"), "Data and storage: backup only")
app:pop()
app:closeAll()
app.queue:stop()
print("Storage page tests passed: " .. count .. " checks")
os.exit(0)
