-- A page fitted to the screen width and taller than the screen (what a
-- rotated Kobo shows): dragging or flicking up and down moves the page,
-- sideways swipes turn it at once, taps step down through it first.
-- KOReader's status bar, dog-ear and flipping icon stay hidden. Real
-- ReaderUI and MuPDF in the SDL runtime. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-reader-fitwidth-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Blitbuffer = require("ffi/blitbuffer")
local Screen = Device.screen
local Reader = dofile(root .. "/plugins/mangalibrary.koplugin/reader.lua")
local Zip = dofile(root .. "/plugins/mangalibrary.koplugin/zip.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end

-- Three pages twice as tall as wide: fitted to the width they are taller
-- than any screen this runs on.
local entries = {}
for i = 1, 3 do
    local bb = Blitbuffer.new(400, 1600, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:paintRect(20, 100 * i, 360, 40, Blitbuffer.COLOR_BLACK)
    local p = TMP .. "/p" .. i .. ".png"
    bb:writePNG(p)
    bb:free()
    entries[i] = { path = p, name = string.format("%04d.png", i) }
end
local path = TMP .. "/tall.cbz"
Zip.write(path, entries)

local function gesture(ui, kind, fields)
    local w, h = Screen:getWidth(), Screen:getHeight()
    local ges = { ges = kind, pos = Geom:new{ x = w / 2, y = h / 2, w = 0, h = 0 },
        time = require("ui/time").now() }
    for k, v in pairs(fields or {}) do ges[k] = v end
    return ui:handleEvent(Event:new("Gesture", ges))
end

-- KOReader's status bar is on (a page number at the bottom), as for books.
G_reader_settings:saveSetting("reader_footer_mode", 1)
local footer_mode_before = G_reader_settings:readSetting("reader_footer_mode")
require("apps/reader/readerui"):showReader(path, nil, true, nil, function(ui)
    check(ui.view.footer_visible, "KOReader shows its status bar before configure")
    -- Page mode, as Reading.applyMode sets it for the manga reading modes.
    if ui.view.page_scroll then ui:handleEvent(Event:new("SetScrollMode", false)) end
    Reader.configure(ui, nil, { fit = "pagewidth" })
end)
UIManager:scheduleIn(2, function()
    local ok, err = xpcall(function()
        local ui = require("apps/reader/readerui").instance
        local view = ui.view
        check(ui and ui.document.file == path, "reader open")
        check(view.zoom_mode == "pagewidth" and not view.page_scroll, "fitted to width, page mode")
        check(view.page_area.h > view.visible_area.h, "page taller than the screen")
        local top, x, w = view.visible_area.y, view.visible_area.x, view.visible_area.w
        check(top == view.page_area.y, "starts at the top of the page")

        -- Drag up by 120 px: the page follows the finger.
        gesture(ui, "pan", { direction = "north", relative = { x = 0, y = -60 } })
        gesture(ui, "pan", { direction = "north", relative = { x = 30, y = -120 } })
        check(view.visible_area.y == top + 120, "drag moved the page by 120, got " .. (view.visible_area.y - top))
        check(view.visible_area.x == x and view.visible_area.w == w, "width and x unchanged")
        gesture(ui, "pan_release", {})
        check(ui.paging.visible_area.y == top + 120, "paging knows the new position")
        check(ui.paging.current_page == 1, "still page 1")

        -- A quick flick up: the page moves by the flick's length.
        gesture(ui, "swipe", { direction = "north", distance = 80 })
        check(view.visible_area.y == top + 200, "flick moved the page by 80")
        -- Down, past the top: stops at the top.
        gesture(ui, "swipe", { direction = "south", distance = 5000 })
        check(view.visible_area.y == top, "flick down stops at the top of the page")
        -- Up, past the bottom: stops at the bottom.
        gesture(ui, "pan", { direction = "north", relative = { x = 0, y = -9000 } })
        gesture(ui, "pan_release", {})
        local bottom = view.page_area.y + view.page_area.h - view.visible_area.h
        check(view.visible_area.y == bottom, "drag up stops at the bottom of the page")

        -- A sideways drag does not move the page.
        gesture(ui, "swipe", { direction = "south", distance = 5000 })
        gesture(ui, "pan", { direction = "west", relative = { x = -200, y = -30 } })
        check(view.visible_area.y == top, "a sideways drag does not move the page")
        gesture(ui, "pan_release", {})

        -- Taps step: the next tap goes down the page, not to page 2; at the
        -- bottom of the page the next tap goes to the next page.
        local w, h = Screen:getWidth(), Screen:getHeight()
        local function tap(x)
            return ui:handleEvent(Event:new("Gesture", { ges = "tap",
                pos = Geom:new{ x = x, y = math.floor(h / 2), w = 0, h = 0 }, time = require("ui/time").now() }))
        end
        tap(w - 10)
        check(ui.paging.current_page == 1 and view.visible_area.y > top, "next tap steps down the page")
        for _ = 1, 20 do
            if ui.paging.current_page ~= 1 then break end
            tap(w - 10)
        end
        check(ui.paging.current_page == 2 and view.visible_area.y == view.page_area.y,
            "taps reach the bottom, then the top of the next page")
        tap(10)
        check(ui.paging.current_page == 1, "a tap on the left goes back")
        ui.paging:onGotoPage(1)

        -- A sideways swipe turns the page at once, with more of it below.
        check(ui.paging.current_page == 1 and view.visible_area.y == top, "back at the top of page 1")
        tap(w - 10)
        check(view.visible_area.y > top, "stepped down page 1")
        gesture(ui, "swipe", { direction = "west", distance = 300 })
        check(ui.paging.current_page == 2, "swipe left mid-page: next page, got " .. tostring(ui.paging.current_page))
        check(view.visible_area.y == view.page_area.y, "the next page starts at its top")
        gesture(ui, "swipe", { direction = "east", distance = 300 })
        check(ui.paging.current_page == 1, "swipe right: previous page")
        gesture(ui, "swipe", { direction = "east", distance = 300 })
        check(ui.paging.current_page == 1 and view.visible_area.y == top, "swipe right on page 1: stays at its top")
        -- Right to left: the directions turn around.
        view.inverse_reading_order = true
        gesture(ui, "swipe", { direction = "east", distance = 300 })
        check(ui.paging.current_page == 2, "right to left: swipe right goes forward")
        gesture(ui, "swipe", { direction = "west", distance = 300 })
        check(ui.paging.current_page == 1, "right to left: swipe left goes back")
        view.inverse_reading_order = false
        -- Past the last page: the end of the chapter.
        ui.paging:onGotoPage(3)
        local ended = 0
        local end_of_book = ui.status.onEndOfBook
        ui.status.onEndOfBook = function() ended = ended + 1; return true end
        gesture(ui, "swipe", { direction = "west", distance = 300 })
        check(ended == 1 and ui.paging.current_page == 3, "swipe left on the last page: end of the chapter")
        ui.status.onEndOfBook = end_of_book
        ui.paging:onGotoPage(2)

        -- KOReader's chrome is hidden: no status bar, the corners and the
        -- bottom strip turn pages instead of showing a dog-ear, the
        -- flipping icon or the status bar.
        check(not view.footer_visible, "no status bar")
        local function tap_at(x, y)
            return ui:handleEvent(Event:new("Gesture", { ges = "tap",
                pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now() }))
        end
        tap_at(math.floor(w / 2), h - 5)
        check(not view.footer_visible, "a tap at the bottom does not show the status bar")
        local page = ui.paging.current_page
        tap_at(w - 5, 5)
        check(not view.dogear_visible and not ui.bookmark:isPageBookmarked(page), "top right: no page bookmark, no dog-ear")
        check(ui.paging.current_page ~= page or view.visible_area.y ~= view.page_area.y, "top right turns the page")
        tap_at(5, 5)
        check(not view.flipping_visible and not ui.paging.page_flipping_mode, "top left: no flipping mode")
        view.dogear:onSetDogearVisibility(true)
        check(not view.dogear_visible, "the dog-ear stays hidden")
        view.footer:onToggleFooterMode()
        check(not view.footer_visible, "the status bar stays hidden")
        check(G_reader_settings:readSetting("reader_footer_mode") == footer_mode_before,
            "KOReader's status bar setting for other books unchanged")

        -- Fit to page: nothing to move, a vertical flick does nothing.
        ui:handleEvent(Event:new("SetZoomMode", "page"))
        local y = view.visible_area.y
        gesture(ui, "swipe", { direction = "north", distance = 80 })
        check(view.visible_area.y == y and ui.paging.current_page == 2, "whole page: flick changes nothing")
        ui:onClose()
    end, debug.traceback)
    if not ok then print("FAIL: " .. err); io.stdout:flush(); os.exit(1) end
    print("reader fit width: " .. checks .. " checks passed")
    io.stdout:flush()
    os.exit(0)
end)
UIManager:scheduleIn(20, function() print("FAIL: timed out"); io.stdout:flush(); os.exit(1) end)
UIManager:run()
