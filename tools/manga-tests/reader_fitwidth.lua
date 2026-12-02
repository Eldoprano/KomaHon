-- A page fitted to the screen width and taller than the screen (what a
-- rotated Kobo shows): dragging or flicking up and down moves the page,
-- sideways swipes still turn it, taps still step through it. Real ReaderUI
-- and MuPDF in the SDL runtime. Run via run.py.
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

require("apps/reader/readerui"):showReader(path, nil, true, nil, function(ui)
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

        -- Taps still step: the next tap goes down the page, not to page 2.
        ui.paging:onGotoViewRel(1)
        check(ui.paging.current_page == 1 and view.visible_area.y > top, "next tap steps down the page")
        -- A sideways swipe still does what a next tap does (KOReader's
        -- swipe): further down the page, at its bottom the next page.
        local before = view.visible_area.y
        gesture(ui, "swipe", { direction = "west", distance = 300 })
        check(ui.paging.current_page == 1 and view.visible_area.y > before, "swipe left: further down, like a tap")
        gesture(ui, "pan", { direction = "north", relative = { x = 0, y = -9000 } })
        gesture(ui, "pan_release", {})
        gesture(ui, "swipe", { direction = "west", distance = 300 })
        check(ui.paging.current_page == 2, "swipe left at the bottom: next page, got " .. tostring(ui.paging.current_page))
        check(view.visible_area.y == view.page_area.y, "the next page starts at its top")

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
