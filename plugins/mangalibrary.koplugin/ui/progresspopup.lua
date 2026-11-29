-- Small centred card with a title, a progress bar and a hint ("tap to keep
-- browsing"). Used while a tapped chapter downloads before it opens. Only
-- the card is redrawn when the progress changes.
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Popup = Kit.Screen:extend{
    name = "mangalibrary_progress",
    covers_fullscreen = false,
}

-- opts: title, detail, hint, on_dismiss
function Popup.show(opts)
    local popup = Popup:new(opts)
    popup:rebuild()
    UIManager:show(popup, "ui", popup.card)
    return popup
end

function Popup:paintTo(bb, x, y)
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
        end
    end
end

function Popup:build()
    local m = self.m
    local w = math.floor(m.w * 0.84)
    local h = S(170)
    local x, y = math.floor((m.w - w) / 2), math.floor((m.h - h) / 2)
    self.card = Geom:new{ x = x, y = y, w = w, h = h }
    -- Tapping anywhere dismisses (the download keeps going).
    self:hit(0, 0, m.w, m.h, function() self:dismiss(true) end)
    self:rect(x, y, w, h, Kit.WHITE)
    self:border(x, y, w, h, S(2), Kit.BLACK, S(10))
    local pad = S(18)
    self:text(self.title or "Downloading", x + pad, y + S(14), w - 2 * pad, { size = 16, bold = true })
    self:text(self.detail or "", x + pad, y + S(46), w - 2 * pad, { size = 14, color = Kit.DARK })
    local bar_y, bar_w = y + S(82), w - 2 * pad
    self:rect(x + pad, bar_y, bar_w, S(10), Kit.LIGHT)
    local f = math.max(0, math.min(1, tonumber(self.fraction) or 0))
    if f > 0 then self:rect(x + pad, bar_y, math.floor(bar_w * f), S(10), Kit.BLACK) end
    self:border(x + pad, bar_y, bar_w, S(10), 1, Kit.BLACK)
    self:text(self.hint or "Tap to keep browsing; the download continues.", x + pad, y + S(110), w - 2 * pad,
        { size = 12, color = Kit.DARK })
end

function Popup:update(detail, fraction)
    if self.closed_popup then return end
    if detail == self.detail and fraction == self.fraction then return end
    self.detail, self.fraction = detail, fraction
    self:rebuild()
    UIManager:setDirty(self, "ui", self.card)
end

function Popup:dismiss(by_user)
    if self.closed_popup then return end
    self.closed_popup = true
    UIManager:close(self, "ui", self.card)
    if by_user and self.on_dismiss then self.on_dismiss() end
end

function Popup:onSwipe() return true end
function Popup:onHold() return true end
function Popup:onBack() self:dismiss(true); return true end
function Popup:onClose() self:dismiss(true); return true end

return Popup
