-- Official Linux KOReader runtime: SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv /repo/tools/manga-tests/ui.lua /repo
-- Real widgets and real fork/pipe/coroutine; HTTP response is stubbed, no network/account needed.
local root = assert(arg[1], "Pass repository root")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-smoke-settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local registered
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function(_, value) registered = value end } } }
assert(registered == plugin and plugin.sources.weebcentral and plugin.sources.mangadex, "Plugin/source initialization")
plugin:home()
UIManager:forceRePaint()
print("UI smoke: plugin initialized and real home menu rendered")
io.stdout:flush()
assert(plugin.active_grid.header_action == "Menu", "Library exposes its menu")
local captured, native_tab, original_menu = nil, nil, plugin.menu
plugin.menu = function(_, title, entries)
    assert(title == "Manga Library")
    captured = entries
end
plugin.ui.menu.onShowMenu = function(_, tab) native_tab = tab end
plugin:headerMenu()
local settings_action, ssh_action
for _, entry in ipairs(captured) do
    if entry.text == "KOReader settings" then settings_action = entry.callback end
    if entry.text == "SSH server unavailable" then ssh_action = entry.callback end
end
assert(settings_action and ssh_action, "Menu exposes native settings and SSH status")
settings_action()
assert(native_tab == 2, "Settings entry opens KOReader settings tab")
plugin.menu = original_menu
local original_items, original_save = plugin.queue.items, plugin.queue._save
plugin.queue.items = {
    { id = "failed", status = "failed", kind = "chapter",
        manga = { title = "Example Manga" }, chapter = { title = "Chapter 18" },
        error = "Page 18: HTTPS connection or timeout failed" },
    { id = "done", status = "done", kind = "chapter",
        manga = { title = "Example Manga" }, chapter = { title = "Chapter 17" } },
    { id = "cancelled", status = "cancelled", kind = "chapter",
        manga = { title = "Example Manga" }, chapter = { title = "Chapter 16" } },
}
plugin.queue._save = function() end -- do not write synthetic jobs to settings
plugin:showDownloads()
local grid = plugin.active_grid
assert(grid.layout_info.layout_mode == "list" and grid.header_action == "Clear",
    "Downloads list and clear action are visible")
local shown, original_show = nil, UIManager.show
UIManager.show = function(_, widget) shown = widget end
grid.on_select(grid.items[1])
UIManager.show = original_show
assert(shown and shown.text:find("Page 18", 1, true)
    and shown.ok_text == "Retry download", "Tapping a failed row shows its actual reason")
plugin.message = function() end
grid.on_header()
assert(#plugin.queue.items == 1 and plugin.queue.items[1].status == "failed",
    "Clear removes done/cancelled and preserves failed jobs")
plugin.queue.items, plugin.queue._save = original_items, original_save
local saved_online, saved_entry, saved_refresh = plugin.online, plugin.entry, plugin.refreshReadStatus
local saved_jobs = plugin.queue.items
plugin.queue.items = {}
plugin.online = function(_, work) work() end
plugin.entry = function() return { downloads = {}, read = {} } end
plugin.refreshReadStatus = function() end
local preview
UIManager.show = function(_, widget) preview = widget end
plugin:queueVolume({ id = "preview", chapters = function()
    return { { id = "e1", title = "Egg 1", number = 1 },
        { id = "e2", title = "Egg 2", number = 2 },
        { id = "e4", title = "Egg 4", number = 4 } }
end }, { id = "series", title = "Mitsudomoe" }, 5)
UIManager.show = original_show
assert(preview and preview.text:find("Egg 1 to Egg 4", 1, true)
    and preview.text:find("number(s) 3", 1, true)
    and preview.ok_text == "Queue chapters", "Volume preview reveals first/last and gaps before download")
plugin.online, plugin.entry, plugin.refreshReadStatus = saved_online, saved_entry, saved_refresh
plugin.queue.items = saved_jobs
plugin:home()
NetworkMgr.isOnline = function() return true end
require("socket.http").request = function(request)
    assert(request.sink("subprocess response"))
    return 1, 200, {}
end
local finished, failure
-- Capture errors surfaced by the plugin, including serialization/return shape.
plugin.message = function(_, message) failure = message end
plugin:online(function()
    assert(plugin.http:get("https://example.org") == "subprocess response", "HTTP child result survives fork and serialization")
    plugin.http.MAX_ATTEMPTS = 1 -- this case checks propagation, not retry timing
    require("socket.http").request = function() return nil, "deliberate connection failure" end
    local ok, err = pcall(plugin.http.get, plugin.http, "https://example.org")
    assert(not ok and err:find("HTTPS connection or timeout failed"), "HTTP child failure propagates through Trapper")
    Trapper:reset()
    finished = true
    UIManager:nextTick(function() UIManager:quit() end)
end)
UIManager:scheduleIn(8, function() failure = failure or "Subprocess smoke timed out"; UIManager:quit() end)
UIManager:run()
assert(finished and not failure, failure or "UI callback did not complete")
print("UI smoke passed: real menu, HTTP subprocess success, HTTP subprocess error, coroutine continuation")
