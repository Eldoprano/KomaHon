local root = assert(arg[1], "Pass repository root")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-reader-smoke-settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
local Reader = dofile(root .. "/plugins/mangalibrary.koplugin/reader.lua")
local lfs = require("libs/libkoreader-lfs")

local dir = os.tmpname() .. "-mangalibrary-reader"
assert(lfs.mkdir(dir))
local image = root .. "/resources/koreader.png"
local volume = { path = dofile(root .. "/tools/manga-tests/legacy_volume.lua")(root, dir .. "/Volume 01 - Chapters 1-2.cbz",
    { { "Chapter 1", 1 }, { "Chapter 2", 2 } }, image) }
assert(Reader.memberPage(volume.path, "Chapter 1") == 1)
assert(Reader.memberPage(volume.path, "Chapter 2") == 2)
assert(Reader.memberPage(volume.path, "Chapter 3") == nil)
assert(Reader.memberPage(volume.path) == nil)

local mode, jumped, previous, next_page, opened_menu, zoom_toggles, zones
local ui = {
    zooming = {
        onSetZoomMode = function(_, value) mode = value end,
        onToggleFreeZoom = function(_, _, gesture)
            zoom_toggles = (zoom_toggles or 0) + 1
            assert(gesture.pos.x == 50)
        end,
    },
    paging = {
        onGotoPage = function(_, page) jumped = page end,
        onGotoViewRel = function(_, delta)
            if delta < 0 then previous = true else next_page = true end
            return true
        end,
    },
    menu = { onTapShowMenu = function() opened_menu = true; return true end },
    registerTouchZones = function(_, value) zones = value end,
}
local previous_touch = Device.isTouchDevice
Device.isTouchDevice = function() return true end
assert(Reader.configure(ui, 2))
Device.isTouchDevice = previous_touch
assert(mode == "page" and jumped == 2 and ui.disable_double_tap == false)
assert(#zones == 7) -- tap x3, double tap, zoomed drag (pan, release, swipe)
zones[1].handler()
zones[2].handler()
zones[3].handler({pos={x=50,y=50}})
zones[4].handler({pos={x=50,y=50}})
assert(previous and next_page and opened_menu and zoom_toggles == 1)
assert(zones[1].screen_zone.ratio_x == 0 and zones[2].screen_zone.ratio_x == 0.68)

local fake_reader = { instance = ui }
function fake_reader:showReader(path, _, _, _, callback)
    assert(path == volume.path)
    callback(ui)
end
package.loaded["apps/reader/readerui"] = fake_reader
assert(Reader.open(volume.path, "Chapter 2"))
assert(jumped == 2)
local bad, reason = Reader.open(dir .. "/missing.cbz")
assert(not bad and reason:match("CBZ"))
print("Reader smoke passed: existing volume chapter seek, page fit, Kobo tap/zoom zones, CBZ launch")
