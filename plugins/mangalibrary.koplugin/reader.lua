-- Optional KOReader CBZ reading with Kobo-like tap zones. No global gesture
-- preferences are changed; this affects only a reader opened by this module.
local lfs = require("libs/libkoreader-lfs")
local Reader = {}

-- Double tap: twice the width of the screen around the tap, and back.
-- KOReader's own toggle first looks for the text block under the finger
-- (a 300 dpi rendering of the page and a layout analysis, about 3 s on a
-- Kobo the first time on each page); a manga page has no such blocks, and
-- the zoom it falls back to is this one.
Reader.ZOOM = 2
Reader.ZOOM_FREE_MB = 64 -- available memory below which caches are freed before zooming
function Reader.toggleZoom(ui, ges, fit)
    local zooming = ui.zooming
    if zooming.zoom_mode == "free" then
        ui:handleEvent(require("ui/event"):new("SetZoomMode", fit or "page"))
        return
    end
    -- The zoomed page is drawn whole (about 20 MB for a moment on a Kobo
    -- Clara): make room first when little is left.
    local Memory = dofile(debug.getinfo(1, "S").source:sub(2):match("(.*/)") .. "memory.lua")
    if Memory.low(Reader.ZOOM_FREE_MB) then
        Memory.log("low before zoom")
        Memory.free(true)
    end
    local page_size = ui.document:getNativePageDimensions(zooming.current_page)
    local dimen = zooming.dimen or ui.dimen
    local before = zooming.zoom
    local zoom = Reader.ZOOM * dimen.w / page_size.w
    zooming.orig_zoom = before
    zooming.zoom = zoom
    ui:handleEvent(require("ui/event"):new("SetZoomMode", "free"))
    if ges and ges.pos and before and before > 0 then
        ui.view:SetZoomCenter(ges.pos.x * zoom / before, ges.pos.y * zoom / before)
    end
end

-- A page drawn while memory is short can come out blank: MuPDF cannot
-- allocate the image, says so on stderr and leaves the page white. Free
-- memory before drawing when little is left, and draw a page that came out
-- all white once more after freeing the caches.
Reader.RENDER_LOW_MB = 24
local function all_white(bb)
    local w, h = bb:getWidth(), bb:getHeight()
    if w < 8 or h < 8 then return false end
    for iy = 1, 15 do
        local y = math.floor(h * iy / 16)
        for ix = 1, 11 do
            if bb:getPixel(math.floor(w * ix / 12), y):getColor8().a ~= 0xFF then return false end
        end
    end
    return true
end
Reader.allWhite = all_white
function Reader.guardRendering(document)
    if not document or document._mangalibrary_render_guard then return end
    document._mangalibrary_render_guard = true
    local Memory = dofile(debug.getinfo(1, "S").source:sub(2):match("(.*/)") .. "memory.lua")
    local logger = require("logger")
    local render = document.renderPage
    local blank = {} -- pages that are white after a second try: really white
    local last_free = 0
    document.renderPage = function(self, pageno, ...)
        if Memory.low(Reader.RENDER_LOW_MB) and os.time() - last_free >= 5 then
            last_free = os.time()
            Memory.log("low before drawing page " .. tostring(pageno))
            Memory.free(true)
        end
        local tile = render(self, pageno, ...)
        if tile and tile.bb and not blank[pageno] then
            local ok, white = pcall(all_white, tile.bb)
            if ok and white then
                logger.warn("mangalibrary: page", pageno, "came out blank; freeing memory and drawing it again")
                Memory.log("blank page " .. tostring(pageno))
                tile = nil
                Memory.free(true) -- also drops the blank tile from the cache
                tile = render(self, pageno, ...)
                local ok2, white2 = pcall(function() return tile and tile.bb and all_white(tile.bb) end)
                if ok2 and white2 then blank[pageno] = true end
            end
        end
        return tile
    end
end

-- KOReader's own reader chrome has no place here: the reader menu (centre
-- tap) has the page slider and the chapter bookmark. Hidden in this reader
-- only, KOReader's settings for other books stay as they are:
--  * the status bar at the bottom (ReaderFooter), and tapping there no
--    longer brings it back;
--  * the dog-ear of KOReader's page bookmarks (top right);
--  * the page-flipping icon (top left).
-- The taps on those corners turn pages instead (see the zones below).
Reader.CHROME_ZONES = { "readerfooter_tap", "tap_top_left_corner", "tap_top_right_corner" }
function Reader.hideChrome(ui)
    local view = ui.view
    if not view then return end
    local dogear = view.dogear
    if dogear and not dogear._mangalibrary_hidden then
        dogear._mangalibrary_hidden = true
        dogear.onSetDogearVisibility = function(this) this.view.dogear_visible = false end
    end
    view.dogear_visible = false
    local flipping = view.flipping
    if flipping and not flipping._mangalibrary_hidden then
        flipping._mangalibrary_hidden = true
        flipping.paintTo = function() end
    end
    local footer = view.footer
    if not (footer and footer.mode_list and footer.applyFooterMode) then return end
    if not footer._mangalibrary_hidden then
        footer._mangalibrary_hidden = true
        local apply = footer.applyFooterMode
        -- Always off, but footer.mode keeps KOReader's choice: its menu
        -- saves footer.mode as the setting for every book.
        footer.applyFooterMode = function(this, mode)
            local keep = mode or this.mode
            apply(this, this.mode_list.off)
            this.mode = keep
        end
        footer.onToggleFooterMode = function() return true end
        footer.TapFooter = function() return false end
    end
    if view.footer_visible then
        footer:applyFooterMode()
        footer.visibility_change = nil
        -- The page gets the footer's height back.
        ui:handleEvent(require("ui/event"):new("ReaderFooterVisibilityChange"))
        require("ui/uimanager"):setDirty(view.dialog, "ui")
    end
end

function Reader.configure(ui, page, opts)
    assert(ui and ui.zooming and ui.paging and ui.menu,
        "KOReader reader is not ready")
    opts = opts or {}
    Reader.guardRendering(ui.document)
    Reader.hideChrome(ui)
    local UIManager = require("ui/uimanager")
    local Event = require("ui/event")
    local time = require("ui/time")
    ui.disable_double_tap = opts.double_tap_zoom == false
    -- UIManager applied the reader's flag when it was shown; apply ours now.
    local Device = require("device")
    if Device.input then Device.input.disable_double_tap = ui.disable_double_tap end
    if not opts.scroll then
        ui.zooming:onSetZoomMode(opts.fit or "page") -- whole page (or width), fitted to screen
    end
    if page then ui.paging:onGotoPage(page) end
    -- Manga is read right-to-left: the left side of the screen moves forward.
    local back_dir, fwd_dir = -1, 1
    if opts.rtl then back_dir, fwd_dir = 1, -1 end
    if not require("device"):isTouchDevice() then return true end

    local tap_overrides = { "tap_forward", "tap_backward", "readermenu_tap", "readermenu_ext_tap" }
    for _, id in ipairs(Reader.CHROME_ZONES) do tap_overrides[#tap_overrides + 1] = id end
    local zones = {
        {
            id = "mangalibrary_previous_page", ges = "tap",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 0.32, ratio_h = 1 },
            overrides = tap_overrides,
            handler = function() return ui.paging:onGotoViewRel(back_dir) end,
        },
        {
            id = "mangalibrary_next_page", ges = "tap",
            screen_zone = { ratio_x = 0.68, ratio_y = 0, ratio_w = 0.32, ratio_h = 1 },
            overrides = tap_overrides,
            handler = function() return ui.paging:onGotoViewRel(fwd_dir) end,
        },
        {
            id = "mangalibrary_reader_menu", ges = "tap",
            screen_zone = { ratio_x = 0.32, ratio_y = 0, ratio_w = 0.36, ratio_h = 1 },
            overrides = tap_overrides,
            handler = function(gesture)
                if opts.on_menu then opts.on_menu(gesture); return true end
                return ui.menu:onTapShowMenu(gesture)
            end,
        },
    }
    if not ui.disable_double_tap then zones[#zones + 1] = {
            id = "mangalibrary_zoom_toggle", ges = "double_tap",
            screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
            overrides = { "double_tap_left_side", "double_tap_right_side",
                "double_tap_top_left_corner", "double_tap_top_right_corner",
                "double_tap_bottom_left_corner", "double_tap_bottom_right_corner" },
            handler = function(gesture)
                Reader.toggleZoom(ui, gesture, opts.fit)
                return true
            end,
        }
    end
    -- Dragging a zoomed page: follow the finger with quick low-quality
    -- refreshes (like Nickel), then redraw it cleanly when the finger lifts.
    -- A page fitted to the width and taller than the screen (a rotated
    -- screen) moves the same way when dragged up or down; sideways swipes
    -- turn the page, and taps step down through it, then to the next.
    local drag = {}
    local function movable()
        local view = ui.view
        if not view or view.page_scroll or not view.visible_area or not view.page_area then return nil end
        if view.zoom_mode == "free" then return "free" end
        if (view.zoom_mode == "pagewidth" or view.zoom_mode == "contentwidth")
            and view.page_area.h > view.visible_area.h then
            return "vertical"
        end
    end
    local function vertical(direction) return direction == "north" or direction == "south" end
    -- `from` moved by dx, dy, kept on the page (only up and down when the
    -- page is fitted to the width: the width stays as it is).
    local function shifted(how, from, dx, dy)
        local view = ui.view
        local area = from:copy()
        if how == "free" then
            area:offsetWithin(view.page_area, dx, dy)
        else
            local bottom = view.page_area.y + view.page_area.h - area.h
            area.y = math.max(view.page_area.y, math.min(bottom, area.y + dy))
        end
        return area
    end
    local function move_to(area)
        local view = ui.view
        if area == view.visible_area then return false end
        view.visible_area = area
        ui:handleEvent(Event:new("ViewRecalculate", view.visible_area, view.page_area))
        return true
    end
    local function finish_drag()
        if not drag.start then return false end
        drag.start = nil
        UIManager:setDirty(ui.view.dialog, "ui")
        return true
    end
    zones[#zones + 1] = {
        id = "mangalibrary_zoom_pan", ges = "pan",
        screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
        overrides = { "paging_pan" },
        handler = function(ges)
            local how = movable()
            if not how or (how == "vertical" and not drag.start and not vertical(ges.direction)) then
                return ui.paging:onPan(nil, ges)
            end
            local view = ui.view
            drag.start = drag.start or view.visible_area:copy()
            if move_to(shifted(how, drag.start, -ges.relative.x, -ges.relative.y)) then
                local t = time.now()
                if not drag.last or t - drag.last >= time.ms(120) then
                    drag.last = t
                    UIManager:setDirty(view.dialog, "fast")
                end
            end
            return true
        end,
    }
    zones[#zones + 1] = {
        id = "mangalibrary_zoom_pan_release", ges = "pan_release",
        screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
        overrides = { "paging_pan_release" },
        handler = function(ges)
            if finish_drag() then return true end
            return ui.paging:onPanRelease(nil, ges)
        end,
    }
    -- A sideways swipe on a page fitted to the width turns the page at
    -- once, even with more of it below (a tap still steps down the page
    -- first). The direction is KOReader's: left goes forward, right to
    -- left reading turns that around.
    local function turn_page(ges)
        local paging = ui.paging
        if paging.bookmark_flipping_mode or paging.page_flipping_mode or paging._pan_has_scrolled
            or G_reader_settings:isTrue("page_turns_disable_swipe") then
            return nil
        end
        local direction = require("ui/bidi").flipDirectionIfMirroredUILayout(ges.direction)
        local diff
        if direction == "west" then diff = 1 elseif direction == "east" then diff = -1 else return nil end
        if ui.view.inverse_reading_order then diff = -diff end
        local target = paging.current_page + diff
        if target > (paging.number_of_pages or 0) then
            -- Past the last page: the end of the chapter, as a tap there.
            ui:handleEvent(Event:new("EndOfBook"))
        elseif target < 1 then
            paging:onGotoViewRel(diff) -- the top of the first page
        else
            paging:onGotoPage(target)
        end
        return true
    end
    -- A quick drag ends as a swipe: keep where the finger left the page
    -- instead of jumping a whole screen.
    zones[#zones + 1] = {
        id = "mangalibrary_zoom_swipe", ges = "swipe",
        screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
        overrides = { "paging_swipe" },
        handler = function(ges)
            if finish_drag() then return true end
            local how = movable()
            if how == "vertical" and not vertical(ges.direction) and turn_page(ges) then return true end
            -- A quick flick up or down that never became a drag: move the
            -- page by the flick's length (at the page's edge: as before).
            if how and vertical(ges.direction) and tonumber(ges.distance) then
                local view = ui.view
                local dy = ges.direction == "north" and ges.distance or -ges.distance
                if move_to(shifted(how, view.visible_area, 0, dy)) then
                    UIManager:setDirty(view.dialog, "ui")
                    return true
                end
            end
            return ui.paging:onSwipe(nil, ges)
        end,
    }
    ui:registerTouchZones(zones)
    return true
end

function Reader.open(path, page)
    if type(path) ~= "string" or not path:lower():match("%.cbz$")
        or lfs.attributes(path, "mode") ~= "file" then
        return false, "A downloaded CBZ file is required."
    end
    local ReaderUI = require("apps/reader/readerui")
    -- Seamless: no "Opening file '…'" popup; full refresh once configured.
    ReaderUI:showReader(path, nil, true, nil, function(ui)
        -- after_open_callback runs inside ReaderUI:init(), before .instance is
        -- assigned; KOReader invokes it as a method, passing the live reader.
        Reader.configure(ui, page)
        require("ui/uimanager"):setDirty(nil, "full")
    end)
    return true
end

return Reader
