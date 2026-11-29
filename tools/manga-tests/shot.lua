-- Screenshot harness: renders plugin screens headless and writes PNGs.
-- EMULATE_READER_W=758 EMULATE_READER_H=1024 SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv shot.lua <repo> <scenario.lua>
local root = assert(arg[1], "Pass repository root")
local scenario = arg[2]
os.execute("rm -rf /tmp/mangalibrary-shot && mkdir -p /tmp/mangalibrary-shot")
os.remove("settings/mangalibrary.lua"); os.remove("settings/mangalibrary.lua.old")
os.execute("rm -rf settings/mangalibrary-chapters settings/mangalibrary-library")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-shot/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
_G.SHOT_DIR = root .. "/tools/manga-tests/shots"
local shots = 0
function _G.shot(name)
    UIManager:forceRePaint()
    local path = SHOT_DIR .. "/" .. name .. ".png"
    Device.screen.bb:writePNG(path)
    shots = shots + 1
    print("SHOT " .. path); io.stdout:flush()
end
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
_G.PLUGIN = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
if scenario then dofile(scenario) else
    PLUGIN:home(); shot("home")
end
print("shots: " .. shots)
os.exit(0)
