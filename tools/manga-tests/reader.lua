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
local block_searches, zoom_center = 0, nil
local ui
ui = {
    zooming = {
        onSetZoomMode = function(_, value) mode = value end,
        -- KOReader's toggle looks for a text block first (seconds on a
        -- Kobo): the double tap must not go through it.
        onToggleFreeZoom = function() block_searches = block_searches + 1 end,
        zoom_mode = "page", zoom = 0.5, current_page = 2, dimen = { w = 600, h = 800 },
    },
    document = { getNativePageDimensions = function() return { w = 1200, h = 1700 } end,
        getPageBlock = function() block_searches = block_searches + 1 end },
    view = { SetZoomCenter = function(_, x, y) zoom_center = { x = x, y = y } end },
    handleEvent = function(_, event)
        if event.handler == "onSetZoomMode" then
            zoom_toggles = (zoom_toggles or 0) + 1
            ui.zooming.zoom_mode = event.args[1]
        end
    end,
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
-- Double tap: twice the screen width (600 px over a 1200 px page: zoom 1),
-- around the tap, without the block search; a second one goes back.
assert(ui.zooming.zoom_mode == "free" and ui.zooming.zoom == 1 and ui.zooming.orig_zoom == 0.5)
assert(zoom_center and zoom_center.x == 100 and zoom_center.y == 100 and block_searches == 0)
zones[4].handler({pos={x=50,y=50}})
assert(ui.zooming.zoom_mode == "page" and zoom_toggles == 2 and block_searches == 0)
-- A page that came out all white is drawn again after memory was freed;
-- one that stays white is left alone from then on.
do
    local Blitbuffer = require("ffi/blitbuffer")
    local renders, white = 0, true
    local doc = { renderPage = function()
        renders = renders + 1
        local bb = Blitbuffer.new(64, 64, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        if not (white and renders == 1) then bb:paintRect(8, 8, 40, 40, Blitbuffer.COLOR_BLACK) end
        return { bb = bb }
    end }
    Reader.guardRendering(doc)
    local tile = doc:renderPage(1)
    assert(renders == 2 and not Reader.allWhite(tile.bb), "a blank page is drawn again")
    tile = doc:renderPage(1)
    assert(renders == 3, "a drawn page is not drawn twice")
    local blank = { renderPage = function()
        renders = renders + 1
        local bb = Blitbuffer.new(64, 64, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        return { bb = bb }
    end }
    Reader.guardRendering(blank)
    renders = 0
    blank:renderPage(4); blank:renderPage(4); blank:renderPage(4)
    assert(renders == 4, "a page that is white is tried twice, once: " .. renders)
end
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
