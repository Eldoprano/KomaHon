-- Small centred card with a title, a progress bar and a hint. Used while a
-- tapped chapter (read online) loads before it opens:
--   1. waiting for its first pages: progress from the queue (app.lua
--      onQueueChange); a tap dismisses ("not now");
--   2. app.lua dismisses it right before it opens the reader on the next
--      tick. Such a dismiss (not by the user) only hands off: the card stays
--      two ticks, taps swallowed, and Reading.open takes it over
--      (Popup.adopt);
--   3. Popup:opening: locked until the reader is ready (Reading.openDone
--      calls finish) or OPEN_TIMEOUT (Reading.openFailed).
-- So the manga page never shows without the card while the reader opens
-- (~3 s on a Glo) and cannot be tapped. Only the card is redrawn when the
-- progress changes.
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Popup = Kit.Screen:extend{
    name = "mangalibrary_progress",
    covers_fullscreen = false,
}

Popup.OPEN_TIMEOUT = 30 -- seconds; a Glo opens a chapter in ~3 s

-- The newest popup (dofile gives every caller its own module table).
local LAST = "mangalibrary.progress_popup"

-- The chapter is opened, not downloaded for keeps: app.lua's
-- "Downloading <chapter>" title reads "Opening <chapter>…".
function Popup.wording(title)
    if type(title) ~= "string" then return title end
    local rest = title:match("^Downloading (.+)$")
    if not rest then return title end
    return "Opening " .. rest:gsub("…$", "") .. "…"
end

-- opts: title, detail, hint, on_dismiss
function Popup.show(opts)
    opts.title = Popup.wording(opts.title)
    local popup = Popup:new(opts)
    popup:rebuild()
    UIManager:show(popup, "ui", popup.card)
    package.loaded[LAST] = popup
    return popup
end

-- The popup being handed off (step 2 above), now owned by the caller.
function Popup.adopt()
    local popup = package.loaded[LAST]
    if type(popup) ~= "table" or popup.closed_popup or not popup.handoff then return nil end
    popup.handoff = nil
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
    -- Tapping anywhere dismisses (the download keeps going); while the
    -- reader opens, taps are swallowed so nothing else starts.
    self:hit(0, 0, m.w, m.h, function() if not self.locked then self:dismiss(true) end end)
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
    self:text(self.hint or "Tap to stop waiting and keep browsing.", x + pad, y + S(110), w - 2 * pad,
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
    if by_user == nil and not self.locked then
        -- The app opens the reader on the next tick (or shows an error):
        -- keep the card up for it, closed later unless Reading.open adopts it.
        self.handoff, self.locked = true, true
        UIManager:tickAfterNext(function()
            if self.handoff then self.handoff = nil; self:dismiss(false) end
        end)
        return
    end
    self.closed_popup, self.handoff = true, nil
    self.open_token = nil
    if self.app and self.app.opening_popup == self then self.app.opening_popup = nil end
    UIManager:close(self, "ui", self.card)
    if by_user and self.on_dismiss then self.on_dismiss() end
end

-- The reader is being opened: stay up, ignore taps, until finish() (the
-- reader is ready) or OPEN_TIMEOUT, which calls on_timeout(popup) (default:
-- close). app.opening_popup points at the popup meanwhile.
function Popup:opening(app, on_timeout)
    if self.closed_popup then return end
    self.app, self.locked = app, true
    if app then app.opening_popup = self end
    self.detail, self.fraction, self.hint = "Opening the reader…", 1, "One moment, please."
    self:rebuild()
    UIManager:setDirty(self, "ui", self.card)
    local token = {}
    self.open_token = token
    UIManager:scheduleIn(Popup.OPEN_TIMEOUT, function()
        if self.open_token ~= token or self.closed_popup then return end
        if on_timeout then return on_timeout(self) end
        self:dismiss(false)
    end)
end

-- The reader is up and covers the screen: close without a refresh.
function Popup:finish()
    if self.closed_popup then return end
    self.closed_popup, self.handoff = true, nil
    self.open_token = nil
    if self.app and self.app.opening_popup == self then self.app.opening_popup = nil end
    UIManager:close(self)
end

function Popup:onSwipe() return true end
function Popup:onHold() return true end
function Popup:onBack() if not self.locked then self:dismiss(true) end return true end
function Popup:onClose() if not self.locked then self:dismiss(true) end return true end

return Popup
