-- Chapter transition page (Mihon shows one between chapters). Shown over the
-- reader when the last page is passed: tapping anywhere continues to the next
-- chapter, the previous-page side (or a swipe back) returns to the last page,
-- and the button in the top-left corner goes back to the manga.
local UIManager = require("ui/uimanager")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Transition = Kit.Screen:extend{ name = "mangalibrary_transition" }

-- opts: finished (chapter), next (chapter or nil), downloaded (bool), rtl,
-- on_next, on_stay, on_back
function Transition.show(opts)
    local screen = Transition:new(opts)
    screen:rebuild()
    UIManager:show(screen, "flashui")
    return screen
end

function Transition:done(action)
    if self.finished_action then return end
    self.finished_action = true
    UIManager:close(self, "flashui")
    local cb = self["on_" .. action]
    if cb then UIManager:nextTick(cb) end
end

function Transition:build()
    local m = self.m
    self:rect(0, 0, m.w, m.h, Kit.WHITE)
    local bar_h = S(56)
    -- Whole screen: continue. Later hits win, so the smaller areas come after.
    self:hit(0, 0, m.w, m.h, function() self:done(self.next and "next" or "back") end)
    local zone_w = math.floor(m.w / 4)
    self:hit(self.rtl and (m.w - zone_w) or 0, bar_h, zone_w, m.h - bar_h, function() self:done("stay") end)
    -- Back to the manga page.
    self:icon("back", m.pad, S(14), S(28))
    self:text("Manga", m.pad + S(36), 0, m.w * 0.5, { size = 16, bold = true, h = bar_h })
    self:hit(0, 0, math.floor(m.w * 0.45), bar_h, function() self:done("back") end)
    self:rect(0, bar_h, m.w, 1, Kit.LIGHT)

    local cw = m.w - 4 * m.pad
    local y = math.floor(m.h * 0.28)
    self:text("Finished", 2 * m.pad, y, cw, { size = 14, color = Kit.DARK })
    y = y + S(26)
    y = y + self:textbox(self.finished and self.finished.title or "Chapter", 2 * m.pad, y, cw, nil,
        { size = 18, bold = true }) + S(24)
    self:rect(2 * m.pad, y, cw, 2, Kit.BLACK)
    y = y + S(24)
    if self.next then
        self:text("Next", 2 * m.pad, y, cw, { size = 14, color = Kit.DARK })
        y = y + S(26)
        y = y + self:textbox(self.next.title or "Chapter", 2 * m.pad, y, cw, nil,
            { size = 22, bold = true }) + S(12)
        self:text(self.downloaded and "Downloaded" or "Not downloaded yet: it downloads first",
            2 * m.pad, y, cw, { size = 13, color = Kit.DARK })
        self:text("Tap to continue", 0, m.h - S(80), m.w, { size = 16, bold = true, align = "center" })
    else
        self:text("There is no next chapter.", 2 * m.pad, y, cw, { size = 18, bold = true })
        self:text("Tap to go back to the manga", 0, m.h - S(80), m.w, { size = 16, bold = true, align = "center" })
    end
    self:text((self.rtl and "Tap the right edge" or "Tap the left edge") .. " to return to the last page",
        0, m.h - S(48), m.w, { size = 12, color = Kit.DARK, align = "center" })
end

function Transition:onSwipe(_, ges)
    local dir = ges.direction
    local forward = self.rtl and "east" or "west"
    local backward = self.rtl and "west" or "east"
    if dir == forward or dir == "north" then self:done(self.next and "next" or "back")
    elseif dir == backward or dir == "south" then self:done("stay") end
    return true
end
function Transition:onNextPage() self:done(self.next and "next" or "back"); return true end
function Transition:onPrevPage() self:done("stay"); return true end
function Transition:onBack() self:done("stay"); return true end
function Transition:onHold() return true end

return Transition
