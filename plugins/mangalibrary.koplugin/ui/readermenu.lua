-- Mihon-style reader menu: a slim bar at the top (back to the manga, titles,
-- chapter bookmark) and one at the bottom (previous/next chapter, page
-- slider, reading mode, fit, rotation, KOReader's full settings). The page
-- stays visible between the bars; tapping it closes the menu.
local Device = require("device")
local Geom = require("ui/geometry")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local ReaderMenu = Kit.Screen:extend{
    name = "mangalibrary_readermenu",
    covers_fullscreen = false,
}

-- opts: title, subtitle, page, total, bookmarked, mode_label, fit_label,
-- on_back, on_prev, on_next, on_page(n), on_bookmark, on_mode, on_fit,
-- on_rotate, on_more
-- Only the two bars change on screen: refresh just those regions (a full
-- 758x1024 update is slow on e-ink), and flash them when closing so no
-- ghost of the menu stays on the page.
function ReaderMenu.show(opts)
    local menu = ReaderMenu:new(opts)
    menu:rebuild()
    UIManager:show(menu, "ui", menu.bars[1])
    UIManager:setDirty(nil, "ui", menu.bars[2])
    return menu
end

function ReaderMenu:refresh(mode)
    if self.dismissed then return end
    self:rebuild()
    UIManager:setDirty(self, mode or "ui", self.bars[2])
end

function ReaderMenu:paintTo(bb, x, y)
    -- Only the bars are opaque; the page shows through in between.
    self.dimen.x, self.dimen.y = x, y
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

function ReaderMenu:dismiss(then_cb)
    if self.dismissed then return end
    self.dismissed = true
    UIManager:close(self, "flashui", self.bars[1])
    UIManager:setDirty(nil, "flashui", self.bars[2])
    if then_cb then UIManager:nextTick(then_cb) end
end

local function act(self, name, keep_open)
    return function()
        local cb = self["on_" .. name]
        if keep_open then
            if cb then cb(self) end
        else
            self:dismiss(cb)
        end
    end
end

function ReaderMenu:build()
    local m = self.m
    -- Tapping the page between the bars closes the menu.
    self:hit(0, 0, m.w, m.h, function() self:dismiss() end)

    -- Top bar.
    local top_h = S(72)
    self:rect(0, 0, m.w, top_h, Kit.WHITE)
    self:rect(0, top_h - 1, m.w, 1, Kit.GRAY)
    self:icon("back", m.edge, math.floor((top_h - m.icon) / 2), m.icon)
    self:hit(0, 0, m.icon + m.edge + m.pad, top_h, act(self, "back"))
    local tx = m.icon + m.edge + m.pad
    local tw = m.w - tx - m.icon - m.edge - 2 * m.pad
    self:text(self.title or "", tx, S(13), tw, { size = 17, bold = true })
    self:text(self.subtitle or "", tx, S(39), tw, { size = 13, color = Kit.DARK })
    local bx = m.w - m.edge - m.icon
    self:icon(self.bookmarked and "bookmark" or "bookmark_border", bx, math.floor((top_h - m.icon) / 2), m.icon)
    self:hit(bx - m.pad, 0, m.w - bx + m.pad, top_h, act(self, "bookmark"))

    -- Bottom bar: chapter navigation and page slider, then the settings row.
    local row1, row2 = S(64), S(74)
    local bottom_h = row1 + row2
    local by = m.h - bottom_h
    self.bars = { Geom:new{ x = 0, y = 0, w = m.w, h = top_h }, Geom:new{ x = 0, y = by, w = m.w, h = bottom_h } }
    self:rect(0, by, m.w, bottom_h, Kit.WHITE)
    self:rect(0, by, m.w, 1, Kit.GRAY)
    local btn_w = S(86)
    self:button("‹ Prev", m.edge, by + S(12), btn_w, S(40), act(self, "prev"))
    self:button("Next ›", m.w - m.edge - btn_w, by + S(12), btn_w, S(40), act(self, "next"))
    local sx, sw = m.edge + m.pad + btn_w, m.w - 2 * m.edge - 2 * m.pad - 2 * btn_w
    local total = math.max(1, self.total or 1)
    local page = math.max(1, math.min(self.page or 1, total))
    local line_y = by + S(38)
    self:rect(sx, line_y, sw, S(4), Kit.LIGHT)
    local fill = total > 1 and math.floor(sw * (page - 1) / (total - 1)) or sw
    self:rect(sx, line_y, fill, S(4), Kit.BLACK)
    self:rrect(sx + fill - S(8), line_y - S(6), S(16), S(16), Kit.BLACK, S(8))
    self:text(page .. " / " .. total, sx, by + S(8), sw, { size = 13, bold = true, align = "center" })
    self.slider = { x = sx, w = sw, y = by, h = row1, total = total }

    local items = {
        { icon = "book", label = self.mode_label or "Mode", name = "mode" },
        { icon = "flip", label = self.fit_label or "Fit", name = "fit" },
        { icon = "grid", label = "Pages", name = "pages" },
        { icon = "refresh", label = "Rotate", name = "rotate" },
        { icon = "settings", label = "More", name = "more" },
    }
    local iw = math.floor(m.w / #items)
    local iy = by + row1
    for i, item in ipairs(items) do
        local ix = (i - 1) * iw
        self:icon(item.icon, ix + math.floor((iw - S(30)) / 2), iy + S(8), S(30))
        self:text(item.label, ix, iy + S(42), iw, { size = 12, align = "center" })
        self:hit(ix, iy, iw, row2, act(self, item.name))
    end
end

-- The page slider needs the tap position, which Kit's hit callbacks do not
-- receive: handle it before the generic hit lookup.
function ReaderMenu:onTap(_, ges)
    local s = self.slider
    local x, y = ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y
    if s and y >= s.y and y < s.y + s.h and x >= s.x - S(8) and x <= s.x + s.w + S(8) then
        local f = math.max(0, math.min(1, (x - s.x) / math.max(1, s.w)))
        local page = math.max(1, math.min(s.total, math.floor(f * (s.total - 1) + 0.5) + 1))
        self.page = page
        if self.on_page then self.on_page(page) end
        self:refresh("ui")
        return true
    end
    return Kit.Screen.onTap(self, _, ges)
end

function ReaderMenu:onSwipe() self:dismiss(); return true end
function ReaderMenu:onHold() return true end
function ReaderMenu:onBack() self:dismiss(); return true end
function ReaderMenu:onClose() self:dismiss(); return true end
function ReaderMenu:onNextPage() return false end
function ReaderMenu:onPrevPage() return false end

-- Turn the device between portrait and landscape.
function ReaderMenu.rotate()
    local screen = Device.screen
    local mode = screen:getRotationMode()
    local new = (mode % 2 == 0) and (mode + 1) or (mode - 1)
    UIManager:broadcastEvent(Event:new("SetRotationMode", new))
end

return ReaderMenu
