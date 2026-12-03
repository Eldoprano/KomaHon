-- Minimal immediate-mode UI kit for e-ink: a full-screen canvas that rebuilds a
-- list of draw ops + hit rectangles. Every screen subclasses Kit.Screen and
-- implements :build(). Sizes scale with the device, so the same layout works
-- on a 6" Kobo Glo, a 10" Elipsa, a Kindle or a phone.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local IconWidget = require("ui/widget/iconwidget")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

local Screen = Device.screen
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local ICONS = HERE .. "../icons/"

-- Image cache shared by every screen (see cached_bb).
local shared = package.loaded["mangalibrary.bbcache"]
if not shared then
    shared = { map = {}, frame = 0, tick = 0, count = 0 }
    package.loaded["mangalibrary.bbcache"] = shared
end
local Kit = {}
Kit.BLACK, Kit.WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
-- Lines and fills.
Kit.GRAY = Blitbuffer.COLOR_GRAY
Kit.LIGHT = Blitbuffer.COLOR_LIGHT_GRAY
Kit.FAINT = Blitbuffer.gray(0.08)
-- Text: black, then DARK (secondary lines, descriptions), then MID (read
-- chapters). Lighter gray text washes out on e-ink: never above 0x55.
Kit.DARK = Blitbuffer.COLOR_GRAY_3
Kit.MID = Blitbuffer.COLOR_GRAY_5
-- Smallest text size (Font:getFace points, scaled by the screen's width):
-- 14 is about 6 pt on a 6-7" panel, at 212 or 300 dpi alike.
Kit.MIN_FONT = 14

function Kit.S(px) return Screen:scaleBySize(px) end
local S = Kit.S
function Kit.width() return Screen:getWidth() end
function Kit.height() return Screen:getHeight() end

-- Layout constants shared by all screens.
function Kit.metrics()
    local w, h = Screen:getWidth(), Screen:getHeight()
    return {
        w = w, h = h,
        pad = S(12), gap = S(8),
        -- Bars are tall and keep their buttons off the screen edges: the
        -- bezel of e-readers makes taps right at the edge hard.
        top_h = S(62), nav_h = S(72), tab_h = S(40), row_h = S(58), edge = S(18), pager_h = S(52),
        icon = S(26), small_icon = S(20),
    }
end

local face_cache = {}
function Kit.face(size, bold)
    size = math.max(tonumber(size) or 16, Kit.MIN_FONT)
    local key = size .. (bold and "b" or "")
    if not face_cache[key] then
        face_cache[key] = Font:getFace(bold and "NotoSans-Bold.ttf" or "cfont", size)
    end
    return face_cache[key]
end

Kit.Screen = InputContainer:extend{
    name = "mangalibrary_screen",
    covers_fullscreen = true,
    page = 1,
}

function Kit.Screen:init()
    self.m = Kit.metrics()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.m.w, h = self.m.h }
    local range = self.dimen
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = range } },
        Hold = { GestureRange:new{ ges = "hold", range = range } },
        Swipe = { GestureRange:new{ ges = "swipe", range = range } },
    }
    if Device:hasKeys() then
        self.key_events = {
            Back = { { Device.input.group.Back } },
            NextPage = { { Device.input.group.PgFwd } },
            PrevPage = { { Device.input.group.PgBack } },
        }
    end
    self.ops, self.hits, self.widgets = {}, {}, {}
    if self.setup then self:setup() end
    self:rebuild()
    -- App:_show does not build the page a second time.
    self.built_fresh = true
end

function Kit.Screen:clear()
    for _, widget in ipairs(self.widgets) do pcall(widget.free, widget, true) end
    self.ops, self.hits, self.widgets = {}, {}, {}
end

function Kit.Screen:rebuild()
    self.built_fresh, self.kept_gen = nil, nil
    self.kept_at = os.time()
    self:clear()
    shared.frame = shared.frame + 1
    self:build()
end

-- Rebuild and request a repaint. "ui" is a fast partial refresh; pass
-- "flashui" occasionally (page changes) to clear e-ink ghosting.
function Kit.Screen:refresh(mode)
    -- Asked to redraw while hidden: the kept page is out of date.
    if self.closed then self.kept_gen = nil; return end
    self:rebuild()
    UIManager:setDirty(self, mode or "ui")
end

-- Something changed in the app (sync finished, download done…): screens
-- without their own handler just redraw.
-- A screen that shows nothing of a running sync skips its progress steps
-- and a sync that changed nothing: a redraw is a second of e-ink work.
function Kit.quietChange(reason)
    return reason == "sync_progress" or reason == "sync_idle"
end
function Kit.Screen:onAppChanged(reason)
    if reason == "sync_progress" then return end
    -- Download progress arrives every 1.5 s while the queue runs. Screens
    -- that show downloads have their own handler; the others (History,
    -- Stats, settings pages...) would repaint the whole page each time.
    if reason == "queue" then return end
    if not self.closed and not self.hidden_by_push then self:refresh() end
end

function Kit.Screen:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.m.w, self.m.h, Kit.WHITE)
    for _, op in ipairs(self.ops) do
        if op.kind == "rect" then
            bb:paintRect(x + op.x, y + op.y, op.w, op.h, op.color)
        elseif op.kind == "border" then
            bb:paintBorder(x + op.x, y + op.y, op.w, op.h, op.size, op.color, op.radius)
        elseif op.kind == "rrect" then
            bb:paintRoundedRect(x + op.x, y + op.y, op.w, op.h, op.color, op.radius)
        elseif op.kind == "widget" then
            op.widget:paintTo(bb, x + op.x, y + op.y)
        elseif op.kind == "invert" then
            bb:invertRect(x + op.x, y + op.y, op.w, op.h)
        end
    end
end

-- Draw primitives ---------------------------------------------------------
function Kit.Screen:rect(x, y, w, h, color)
    self.ops[#self.ops + 1] = { kind = "rect", x = x, y = y, w = w, h = h, color = color or Kit.BLACK }
end
function Kit.Screen:border(x, y, w, h, size, color, radius)
    self.ops[#self.ops + 1] = { kind = "border", x = x, y = y, w = w, h = h,
        size = size or 1, color = color or Kit.BLACK, radius = radius }
end
function Kit.Screen:rrect(x, y, w, h, color, radius)
    self.ops[#self.ops + 1] = { kind = "rrect", x = x, y = y, w = w, h = h,
        color = color or Kit.BLACK, radius = radius or S(6) }
end
function Kit.Screen:invert(x, y, w, h)
    self.ops[#self.ops + 1] = { kind = "invert", x = x, y = y, w = w, h = h }
end
--- Answers a tap that starts something slow: the area is shown inverted at
-- once, before the work keeps the UI busy. Returns the mark; give it to
-- released() when the work is done, so the page looks as before when it is
-- shown again.
function Kit.Screen:pressed(x, y, w, h)
    local mark = { kind = "invert", x = x, y = y, w = w, h = h }
    self.ops[#self.ops + 1] = mark
    UIManager:setDirty(self, "fast", Geom:new{ x = self.dimen.x + x, y = self.dimen.y + y, w = w, h = h })
    UIManager:forceRePaint()
    return mark
end
function Kit.Screen:released(mark)
    for i = #self.ops, 1, -1 do
        if self.ops[i] == mark then return table.remove(self.ops, i) end
    end
end
function Kit.Screen:widget(widget, x, y)
    self.widgets[#self.widgets + 1] = widget
    self.ops[#self.ops + 1] = { kind = "widget", widget = widget, x = x, y = y }
    return widget
end
-- Single line text, truncated with an ellipsis. align: left|center|right.
-- Returns the rendered height.
function Kit.Screen:text(str, x, y, w, opts)
    opts = opts or {}
    local widget = TextWidget:new{
        text = tostring(str or ""), face = Kit.face(opts.size or 16, opts.bold),
        max_width = w, fgcolor = opts.color or Kit.BLACK, bold = opts.bold and false,
        padding = 0,
    }
    local size = widget:getSize()
    local dx = 0
    if opts.align == "center" then dx = math.floor((w - size.w) / 2)
    elseif opts.align == "right" then dx = w - size.w end
    local dy = opts.h and math.floor((opts.h - size.h) / 2) or 0
    self:widget(widget, x + math.max(0, dx), y + dy)
    return size.h, size.w
end
function Kit.Screen:measure(str, size, bold)
    local widget = TextWidget:new{ text = tostring(str or ""), face = Kit.face(size or 16, bold), padding = 0 }
    local dim = widget:getSize()
    widget:free()
    return dim.w, dim.h
end
-- Multi-line text box clipped to h with an ellipsis. Returns used height.
function Kit.Screen:textbox(str, x, y, w, h, opts)
    opts = opts or {}
    local widget = TextBoxWidget:new{
        text = tostring(str or ""), width = w, height = h,
        face = Kit.face(opts.size or 16, opts.bold), fgcolor = opts.color or Kit.BLACK,
        alignment = opts.align or "left", line_height = opts.line_height or 0.15,
        height_overflow_show_ellipsis = true, height_adjust = not h and true or nil,
    }
    self:widget(widget, x, y)
    return widget:getSize().h
end
function Kit.Screen:icon(name, x, y, size, opts)
    local file = name:find("/", 1, true) and name or (ICONS .. name .. ".svg")
    local widget = IconWidget:new{ file = file, width = size, height = size, alpha = true }
    if opts and opts.invert then
        -- Draw black-on-white, then invert the square: a white icon on black.
        self:rect(x, y, size, size, Kit.WHITE)
        self:widget(widget, x, y)
        self:invert(x, y, size, size)
        return
    end
    self:widget(widget, x, y)
end
-- Decoded, scaled covers are cached (LRU) so page turns and refreshes on slow
-- e-readers do not decode JPEGs again.
-- One cache for every screen (each screen file loads its own copy of Kit).
-- Entries drawn by the build in progress are never freed, so the visible
-- page cannot lose an image it is still showing.
local BB_MAX = 48
local function evict()
    while shared.count > BB_MAX do
        local victim, oldest
        for key, e in pairs(shared.map) do
            if e.frame ~= shared.frame and (not oldest or e.tick < oldest) then victim, oldest = key, e.tick end
        end
        if not victim then return end
        pcall(shared.map[victim].bb.free, shared.map[victim].bb)
        shared.map[victim] = nil
        shared.count = shared.count - 1
    end
end
local function cached_bb(path, w, h)
    local attr = lfs.attributes(path)
    if not attr or attr.mode ~= "file" then return nil end
    local key = path .. "|" .. w .. "x" .. h .. "|" .. tostring(attr.modification)
    shared.tick = shared.tick + 1
    local hit = shared.map[key]
    if hit then
        hit.tick, hit.frame = shared.tick, shared.frame
        return hit.bb
    end
    local RenderImage = require("ui/renderimage")
    local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, path, false)
    if not ok or not bb then return nil end
    local iw, ih = bb:getWidth(), bb:getHeight()
    local scale = math.min(w / iw, h / ih)
    local tw, th = math.max(1, math.floor(iw * scale + 0.5)), math.max(1, math.floor(ih * scale + 0.5))
    local ok2, scaled = pcall(RenderImage.scaleBlitBuffer, RenderImage, bb, tw, th, true)
    if not ok2 or not scaled then pcall(bb.free, bb); return nil end
    shared.map[key] = { bb = scaled, tick = shared.tick, frame = shared.frame }
    shared.count = shared.count + 1
    evict()
    return scaled
end
Kit.cached_bb = cached_bb
-- Free every cached cover (memory.lua, while no screen is drawn: a screen
-- shown again checks its images with Kit.keepImages and builds them anew).
function Kit.dropImages()
    for key, e in pairs(shared.map) do
        pcall(e.bb.free, e.bb)
        shared.map[key] = nil
    end
    shared.count = 0
end
-- A screen that shows draw ops it kept from an earlier build (manga page
-- after "All chapters") checks that their cached images still exist and
-- marks them as drawn now, so they are not evicted while on screen.
function Kit.keepImages(ops)
    local live = {}
    for _, e in pairs(shared.map) do live[e.bb] = e end
    for _, op in ipairs(ops) do
        local image = op.kind == "widget" and op.widget.image_disposable == false and op.widget.image
        if image then
            local e = live[image]
            if not e then return false end
            shared.tick = shared.tick + 1
            e.tick, e.frame = shared.tick, shared.frame
        end
    end
    return true
end
function Kit.Screen:image(path, x, y, w, h, opts)
    if type(path) ~= "string" then return false end
    local bb = cached_bb(path, w, h)
    if not bb then return false end
    local widget = ImageWidget:new{ image = bb, image_disposable = false, width = bb:getWidth(),
        height = bb:getHeight(), alpha = false }
    local bw, bh = bb:getWidth(), bb:getHeight()
    self:widget(widget, x + math.floor((w - bw) / 2), y + math.floor((h - bh) / 2))
    return true
end
function Kit.Screen:hit(x, y, w, h, on_tap, on_hold, data)
    self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, tap = on_tap, hold = on_hold, data = data }
end

-- Composite helpers -------------------------------------------------------
-- Top app bar. opts: title, subtitle, back(fn), actions {{icon=, cb=, label=}}
-- Returns its height.
function Kit.Screen:topBar(opts)
    local m = self.m
    local h = m.top_h
    local x = m.edge
    if opts.selection then
        self:rect(0, 0, m.w, h, Kit.BLACK)
    end
    local inv = opts.selection and { invert = true } or nil
    if opts.back then
        self:icon(opts.close_icon and "close" or "back", x, math.floor((h - m.icon) / 2), m.icon, inv)
        self:hit(0, 0, x + m.icon + m.pad, h, opts.back)
        x = x + m.icon + m.pad * 1.5
    end
    local actions = opts.actions or {}
    local actions_w = #actions * (m.icon + m.pad * 1.6)
    -- Incognito mode on: its icon sits before the actions on every screen.
    local incognito = not opts.selection and self.app and self.app.pref and self.app:pref("incognito")
    if incognito then actions_w = actions_w + m.icon + m.pad * 1.6 end
    local tw = m.w - x - actions_w - m.pad
    local color = opts.selection and Kit.WHITE or Kit.BLACK
    -- Root screens opened with `queue_status_line` (the library, App:showTab)
    -- show the download queue under their title while it has work; a tap
    -- opens the queue.
    local status_cb
    if not opts.subtitle and not opts.selection and not opts.back and self.queue_status_line
        and self.app and self.app.queueStatus then
        local ok, text = pcall(self.app.queueStatus, self.app)
        if ok and text then
            opts.subtitle = text
            status_cb = function() self.app:open("downloads") end
        end
    end
    if opts.subtitle then
        local dy = math.floor((h - S(50)) / 2)
        self:text(opts.title, x, dy + S(6), tw, { size = 19, bold = true, color = color })
        self:text(opts.subtitle, x, dy + S(29), tw, { size = 12, color = opts.selection and Kit.WHITE or Kit.DARK })
        if status_cb then self:hit(x, 0, tw, h, status_cb) end
    else
        self:text(opts.title, x, 0, tw, { size = 20, bold = true, h = h, color = color })
    end
    local ax = m.w - m.edge - m.icon
    for i = #actions, 1, -1 do
        local action = actions[i]
        if action.label then
            local lw = self:measure(action.label, 15, true)
            ax = ax - lw + m.icon
            self:text(action.label, ax, 0, lw + 2, { size = 15, bold = true, h = h, color = color })
            self:hit(ax - m.pad / 2, 0, lw + m.pad, h, action.cb, action.hold)
        else
            self:icon(action.icon, ax, math.floor((h - m.icon) / 2), m.icon, inv)
            self:hit(ax - m.pad * 0.8, 0, m.icon + m.pad * 1.6, h, action.cb, action.hold)
        end
        ax = ax - m.icon - m.pad * 1.6
    end
    if incognito then
        -- Same slot and spacing as the action icons; tapping offers to turn it off.
        self:icon("incognito", ax, math.floor((h - m.icon) / 2), m.icon)
        self:hit(ax - m.pad * 0.8, 0, m.icon + m.pad * 1.6, h, function()
            self.app:confirm("Incognito mode is on: no history, no search terms, neutral sleep screen.\nTurn it off?",
                "Turn off", function()
                    self.app:setPref("incognito", false)
                    local top = self.app:top()
                    if top and top.refresh then top:refresh() end
                end)
        end)
    end
    if not opts.selection and not opts.no_line then self:rect(0, h - 1, m.w, 1, Kit.GRAY) end
    return h
end

Kit.TABS = {
    { id = "library", label = "Library", icon = "library" },
    { id = "updates", label = "Updates", icon = "updates" },
    { id = "history", label = "History", icon = "history" },
    { id = "browse", label = "Browse", icon = "browse" },
    { id = "more", label = "More", icon = "more" },
}
-- Bottom navigation like Mihon. Returns its top y.
function Kit.Screen:bottomNav(active, on_tab, badges)
    local m = self.m
    -- Pending extension updates badge the Browse tab on every screen.
    local ext = self.app and self.app.extensions
    if ext and ext.updateCount and not (badges and badges.browse) then
        local ok, n = pcall(ext.updateCount, ext)
        if ok and n and n > 0 then
            local copy = {}
            for k, v in pairs(badges or {}) do copy[k] = v end
            copy.browse = n
            badges = copy
        end
    end
    local y = m.h - m.nav_h
    self:rect(0, y, m.w, 1, Kit.BLACK)
    local tw = m.w / #Kit.TABS
    for i, tab in ipairs(Kit.TABS) do
        local x = math.floor((i - 1) * tw)
        local is_active = tab.id == active
        local isz = S(30) -- sized for the tall bar (m.nav_h)
        if is_active then
            self:rrect(math.floor(x + tw / 2 - isz * 1.15), y + S(6), math.floor(isz * 2.3), isz + S(6), Kit.LIGHT, S(16))
        end
        self:icon(tab.icon, math.floor(x + (tw - isz) / 2), y + S(9), isz)
        self:text(tab.label, x, y + S(9) + isz + S(2), math.floor(tw), { size = 12, bold = is_active, align = "center" })
        local badge = badges and badges[tab.id]
        if badge and badge ~= 0 then
            self:badge(tostring(badge), math.floor(x + tw / 2 + isz * 0.35), y + S(4), true)
        end
        self:hit(x, y, math.ceil(tw), m.nav_h, function()
            if is_active then
                -- Tapping the tab you are on is Mihon's shortcut (the
                -- screen's onTabReselect: Library → display sheet, Updates →
                -- download queue, History → resume, Browse → global search,
                -- More → settings). Screens without one go to their first page.
                if self.onTabReselect then self:onTabReselect()
                elseif self.goPage and (self.page or 1) ~= 1 then self:goPage(1) end
            else
                on_tab(tab.id)
            end
            -- The second tap of a double tap (or an impatient one on slow
            -- e-ink) must not land on what just opened, nor fire the
            -- shortcut of the tab that was just switched to.
            Kit.swallowTaps()
        end)
    end
    return y
end

-- Eat every touch for a moment (an invisible modal widget on top).
Kit.SWALLOW_SECONDS = 0.5
function Kit.swallowTaps(seconds)
    if Kit.swallower then UIManager:close(Kit.swallower) end
    local eater = InputContainer:new{ name = "mangalibrary_swallow", modal = true, invisible = true,
        dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() } }
    function eater:onGesture() return true end
    function eater:paintTo() end
    Kit.swallower = eater
    UIManager:show(eater)
    UIManager:scheduleIn(seconds or Kit.SWALLOW_SECONDS, function()
        UIManager:close(eater)
        if Kit.swallower == eater then Kit.swallower = nil end
    end)
end

-- Small rounded label (unread count, "Downloaded", language…).
function Kit.Screen:badge(str, x, y, inverted, size)
    local fs = size or 11
    local w, h = self:measure(str, fs, true)
    local bw, bh = w + S(8), h + S(2)
    if inverted then self:rrect(x, y, bw, bh, Kit.BLACK, S(4))
    else
        self:rrect(x, y, bw, bh, Kit.WHITE, S(4))
        self:border(x, y, bw, bh, 1, Kit.BLACK, S(4))
    end
    self:text(str, x + S(4), y + S(1), w + 1, { size = fs, bold = true, color = inverted and Kit.WHITE or Kit.BLACK })
    return bw, bh
end

-- Horizontal tab strip (library categories, browse tabs). Paginates itself
-- when the tabs do not fit. Returns its height.
function Kit.Screen:tabStrip(tabs, active, y, on_select, opts)
    local m = self.m
    local h = m.tab_h
    local widths, total = {}, 0
    for i, tab in ipairs(tabs) do
        local label = tab.label .. (tab.count and ("  " .. tab.count) or "")
        local w = self:measure(label, 14, true) + 2 * m.pad
        widths[i] = { w = w, label = label }
        total = total + w
    end
    local fill = opts and opts.fill and total <= m.w
    local x = 0
    -- Keep the active tab visible: start from a window containing it.
    self.tab_offset = self.tab_offset or 0
    local start = 1
    if total > m.w then
        local acc = 0
        for i = active, 1, -1 do
            acc = acc + widths[i].w
            if acc > m.w - S(40) then start = i + 1; break end
            start = i
        end
        if start > 1 then
            self:text("‹", 0, y, S(20), { size = 18, bold = true, h = h, align = "center" })
            self:hit(0, y, S(22), h, function() on_select(math.max(1, start - 1)) end)
            x = S(22)
        end
    end
    for i = start, #tabs do
        local w = fill and math.floor(m.w / #tabs) or widths[i].w
        if x + w > m.w then
            self:text("›", m.w - S(20), y, S(20), { size = 18, bold = true, h = h, align = "center" })
            self:hit(m.w - S(24), y, S(24), h, function() on_select(i) end)
            break
        end
        local is_active = i == active
        self:text(widths[i].label, x, y, w, { size = 14, bold = is_active, h = h, align = "center",
            color = is_active and Kit.BLACK or Kit.DARK })
        if is_active then self:rect(x + S(6), y + h - S(4), w - S(12), S(3), Kit.BLACK) end
        self:hit(x, y, w, h, function() on_select(i) end)
        x = x + w
    end
    self:rect(0, y + h - 1, m.w, 1, Kit.LIGHT)
    return h
end

-- Pager row: "‹  2 / 5  ›". Returns its height.
function Kit.Screen:pager(page, total, y, on_page, extra_label, opts)
    -- « ‹  page / total  › »  — big buttons away from the screen edges.
    -- opts.no_last: the last page is not known yet (sources that page on).
    local m = self.m
    local h = m.pager_h
    total = math.max(1, total)
    self:rect(0, y, m.w, 1, Kit.LIGHT)
    local label = extra_label or string.format("%d / %d", page, total)
    self:text(label, 0, y, m.w, { size = 15, bold = true, h = h, align = "center" })
    local bw, bh, gap = S(54), S(38), S(10)
    local by = y + math.floor((h - bh) / 2)
    local function btn(glyph, x, target)
        self:border(x, by, bw, bh, S(2), Kit.BLACK, S(8))
        self:text(glyph, x, by - S(2), bw, { size = 24, bold = true, h = bh, align = "center" })
        -- The tap area covers the whole bar height around the button.
        self:hit(x - gap / 2, y, bw + gap, h, function() on_page(target) end)
    end
    if page > 1 then
        btn("«", m.edge, 1)
        btn("‹", m.edge + bw + gap, page - 1)
    end
    if page < total then
        btn("›", m.w - m.edge - 2 * bw - gap, page + 1)
        if not (opts and opts.no_last) then btn("»", m.w - m.edge - bw, total) end
    end
    return h
end

-- Pill button. style: "filled" | "outline" | "text". Returns width.
function Kit.Screen:button(label, x, y, w, h, cb, style, icon)
    style = style or "outline"
    if style == "filled" then self:rrect(x, y, w, h, Kit.BLACK, S(8))
    elseif style == "outline" then self:border(x, y, w, h, S(2), Kit.BLACK, S(8)) end
    local color = style == "filled" and Kit.WHITE or Kit.BLACK
    if icon then
        local isz = math.min(h - S(10), self.m.small_icon)
        local tw = self:measure(label, 14, true)
        local total = isz + S(6) + tw
        local sx = x + math.floor((w - total) / 2)
        self:icon(icon, sx, y + math.floor((h - isz) / 2), isz, style == "filled" and { invert = true } or nil)
        self:text(label, sx + isz + S(6), y, tw + 2, { size = 14, bold = true, h = h, color = color })
    else
        self:text(label, x, y, w, { size = 14, bold = true, h = h, align = "center", color = color })
    end
    if cb then self:hit(x, y, w, h, cb) end
    return w
end

-- Centered message for empty/loading/error states.
function Kit.Screen:centerMessage(text, y, h, opts)
    local m = self.m
    local bh = math.min(h, S(200))
    local ty = y + math.floor((h - bh) / 2)
    if opts and opts.icon then
        self:icon(opts.icon, math.floor((m.w - S(48)) / 2), ty - S(56), S(48))
    end
    self:textbox(text, m.pad * 3, ty, m.w - m.pad * 6, bh, { size = 16, align = "center", color = Kit.DARK })
    if opts and opts.button then
        local bw = math.min(m.w - 6 * m.pad, S(220))
        self:button(opts.button, math.floor((m.w - bw) / 2), ty + S(90), bw, S(42), opts.cb, "outline")
    end
end

-- Event handling ------------------------------------------------------------
local function find(hits, x, y)
    for i = #hits, 1, -1 do
        local h = hits[i]
        if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + h.h then return h end
    end
end
function Kit.Screen:onTap(_, ges)
    -- Just back from the reader: a second, impatient tap on the slow e-ink
    -- screen must not hit this screen's back arrow too.
    if self.tap_guard_until and require("socket").gettime() < self.tap_guard_until then return true end
    local hit = find(self.hits, ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y)
    if hit and hit.tap then hit.tap(hit.data) end
    return true
end
function Kit.Screen:onHold(_, ges)
    local hit = find(self.hits, ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y)
    if hit then
        if hit.hold then hit.hold(hit.data) elseif hit.tap then hit.tap(hit.data) end
    end
    return true
end
function Kit.Screen:onSwipe(_, ges)
    local dir = ges.direction
    if dir == "west" or dir == "north" then return self:onNextPage() end
    if dir == "east" or dir == "south" then
        if dir == "east" and self.swipe_back and (self.page or 1) <= 1 then return self:onBack() end
        return self:onPrevPage()
    end
    return true
end
function Kit.Screen:onNextPage()
    if self.goPage then self:goPage((self.page or 1) + 1) end
    return true
end
function Kit.Screen:onPrevPage()
    if self.goPage then self:goPage((self.page or 1) - 1) end
    return true
end
function Kit.Screen:onBack()
    if self.on_back then self.on_back() end
    return true
end
function Kit.Screen:onClose() return self:onBack() end
-- A screen with keep_on_push that is hidden by another screen (App:push sets
-- kept_gen) keeps its drawn page; App:_show shows it again without building
-- it when nothing changed. Any other close frees the page.
function Kit.Screen:onCloseWidget()
    local hiding = not self.closed and self.hidden_by_push and self.kept_gen ~= nil
    self.closed = true
    if not hiding then
        self.kept_gen = nil
        self:clear()
    end
    if self.on_closed then self.on_closed() end
end
-- True when the kept page can be shown as it is: drawn under the same
-- App:uiGen(), recent, and its cover images are still in the image cache.
Kit.KEEP_SECONDS = 600
function Kit.Screen:reuseKept(gen)
    local ok = self.kept_gen ~= nil and self.kept_gen == gen and #self.ops > 0
        and os.time() - (self.kept_at or 0) < Kit.KEEP_SECONDS
        and (not self.canReuse or self:canReuse())
        and Kit.keepImages(self.ops)
    return ok and true or false
end

-- Grid helper: compute card size for a cover grid in a given area.
function Kit.coverGrid(area_w, area_h, columns, pad, gap, title_lines)
    columns = columns or (area_w >= S(560) and 3 or 2)
    local card_w = math.floor((area_w - 2 * pad - gap * (columns - 1)) / columns)
    local cover_h = math.floor(card_w * 1.45)
    local title_h = S(16) * (title_lines or 2) + S(6)
    local card_h = cover_h + title_h
    local rows = math.max(1, math.floor((area_h - pad + gap) / (card_h + gap)))
    -- If one row leaves lots of space, shrink covers slightly to fit another.
    local extra = area_h - pad - rows * (card_h + gap)
    if extra > card_h * 0.55 then
        local target_h = math.floor((area_h - pad + gap) / (rows + 1)) - gap
        cover_h = target_h - title_h
        card_h = target_h
        rows = rows + 1
    end
    return { columns = columns, rows = rows, card_w = card_w, card_h = card_h,
        cover_h = cover_h, per_page = columns * rows }
end

-- Cover card: cover image (or title placeholder), badges, title below.
function Kit.Screen:coverCard(item, x, y, g, opts)
    opts = opts or {}
    local w, ch = g.card_w, g.cover_h
    self:rect(x, y, w, ch, Kit.FAINT)
    local drawn = self:image(item.cover_path, x, y, w, ch)
    if not drawn then
        self:textbox(item.title or "", x + S(6), y + S(10), w - S(12), ch - S(20),
            { size = 14, bold = true, align = "center", color = Kit.DARK })
    end
    self:border(x, y, w, ch, 1, Kit.GRAY)
    if item.dim then
        -- In-library marker for browse results (Mihon dims these).
        self:badge("In library", x + S(4), y + S(4), true)
    end
    local bx = x + S(4)
    if item.chapter then
        local bw = self:badge(item.chapter, bx, y + S(4), true)
        bx = bx + bw + S(2)
    end
    if item.unread and item.unread > 0 then
        local bw = self:badge(tostring(item.unread), bx, y + S(4), true)
        bx = bx + bw + S(2)
    end
    if item.downloaded and item.downloaded > 0 then
        self:badge(tostring(item.downloaded), bx, y + S(4), false)
    end
    if item.lang then
        local lw = self:measure(item.lang, 10, true)
        self:badge(item.lang, x + w - lw - S(12), y + S(4), false, 10)
    end
    if item.selected then
        self:rect(x, y, w, S(5), Kit.BLACK)
        self:border(x - S(3), y - S(3), w + S(6), ch + S(6), S(4), Kit.BLACK)
        self:icon("checkbox", x + w - S(30), y + ch - S(30), S(26))
    end
    self:textbox(item.title or "Untitled", x, y + ch + S(4), w, g.card_h - ch - S(4),
        { size = 13, bold = true, line_height = 0.05 })
    self:hit(x, y, w, g.card_h, opts.on_tap, opts.on_hold, item)
    -- Mihon's "continue reading" button in the cover's corner. The touch area
    -- is larger than the drawn button so it is easy to hit on e-ink.
    if opts.on_continue and not item.selected then
        local b = math.max(S(30), math.floor(math.min(w, ch) * 0.24))
        local bx2, by2 = x + w - b - S(5), y + ch - b - S(5)
        self:rrect(bx2 - 1, by2 - 1, b + 2, b + 2, Kit.WHITE, S(7))
        self:rrect(bx2, by2, b, b, Kit.BLACK, S(6))
        self:icon("play", bx2 + math.floor(b * 0.15), by2 + math.floor(b * 0.15), b - 2 * math.floor(b * 0.15), { invert = true })
        local pad = S(10)
        self:hit(bx2 - pad, by2 - pad, b + 2 * pad, b + 2 * pad, opts.on_continue, opts.on_hold, item)
    end
end

return Kit
