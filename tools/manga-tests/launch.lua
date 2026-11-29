-- Check the NickelMenu launcher environment opens the dedicated grid.
local root = assert(arg[1])
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-launch-settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local registered
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function(_, value) registered = value end } } }
assert(registered == plugin)
UIManager:scheduleIn(0.2, function()
    assert(plugin.active_grid and plugin.active_tab == "Library", "Direct launcher did not show library grid")
    plugin:returnToKobo()
end)
UIManager:scheduleIn(3, function() error("Direct launcher timed out") end)
UIManager:run()
print("Direct NickelMenu launcher opened Library grid and returned to Kobo")
