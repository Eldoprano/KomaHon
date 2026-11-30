-- More tab: toggles and entry points, like Mihon's "More" screen.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local More = Kit.Screen:extend{ name = "mangalibrary_more", keep_on_push = true }

function More:build()
    local app, m = self.app, self.m
    local y = 0
    -- Logo header
    local logo_h = S(96)
    self:icon("library", math.floor((m.w - S(48)) / 2), S(14), S(48))
    self:text("KomaHon", 0, S(66), m.w, { size = 16, bold = true, align = "center" })
    y = logo_h
    self:rect(0, y, m.w, 1, Kit.LIGHT)
    local pending = 0
    for _, job in ipairs(app.queue:list()) do
        if job.status == "queued" or job.status == "downloading" or job.status == "building" then pending = pending + 1 end
    end
    local gone = app:goneCount()
    local rows = {
        -- Manga of sources that no longer exist: the way forward, while there are any.
        gone > 0 and { icon = "swap", title = "Migrate " .. gone .. " manga from removed sources",
          subtitle = "Their sources are no longer available", cb = function() app:open("migrate", { gone = true }) end }
          or false,
        { icon = "download", title = "Downloaded only", subtitle = "Filters all manga in your library",
          check = app:pref("downloaded_only"), cb = function() app:setPref("downloaded_only", not app:pref("downloaded_only")) end },
        { icon = "incognito", title = "Incognito mode", subtitle = "Pauses reading history",
          check = app:pref("incognito"), cb = function() app:setPref("incognito", not app:pref("incognito")) end },
        { divider = true },
        { icon = "queued", title = "Download queue", subtitle = pending > 0 and (pending .. " remaining") or nil,
          cb = function() app:open("downloads") end },
        { icon = "label", title = "Categories", cb = function() app:open("categories") end },
        { icon = "stats", title = "Statistics", cb = function() app:open("stats") end },
        { icon = "storage", title = "Data and storage", cb = function() app:open("options", { kind = "data" }) end },
        { divider = true },
        { icon = "settings", title = "Settings", cb = function() self:onTabReselect() end },
        { icon = "info", title = "About", cb = function()
            dofile(HERE .. "about.lua").show(app)
        end },
        { icon = "folder", title = "KOReader file browser", subtitle = "Leave KomaHon (it stays a tap away in the menu)",
          cb = function() app:closeAll() end },
        { icon = "exit", title = "Exit KOReader", subtitle = require("device"):isKobo() and "Return to Kobo's home screen" or nil,
          cb = function() app:exitToSystem() end },
    }
    local nav_y = m.h - m.nav_h
    local row_h = S(56)
    local ry = y + S(4)
    for _, row in ipairs(rows) do
        if not row then -- left out
        elseif row.divider then
            self:rect(0, ry + S(4), m.w, 1, Kit.LIGHT); ry = ry + S(9)
        elseif ry + row_h <= nav_y then
            self:icon(row.icon, m.pad * 1.5, ry + math.floor((row_h - S(26)) / 2), S(26))
            local x = m.pad * 3 + S(26)
            local tw = m.w - x - m.pad - (row.check ~= nil and S(40) or 0)
            if row.subtitle then
                self:text(row.title, x, ry + S(8), tw, { size = 16 })
                self:text(row.subtitle, x, ry + S(32), tw, { size = 12, color = Kit.DARK })
            else
                self:text(row.title, x, ry, tw, { size = 16, h = row_h })
            end
            if row.check ~= nil then
                self:icon(row.check and "checkbox" or "checkbox_blank", m.w - m.pad - S(28), ry + math.floor((row_h - S(28)) / 2), S(28))
            end
            self:hit(0, ry, m.w, row_h, function() row.cb(); if not self.closed then self:refresh() end end)
            ry = ry + row_h
        end
    end
    self:bottomNav("more", function(id) app:showTab(id) end)
end

-- Settings; also a second tap on the More tab.
function More:onTabReselect() self.app:open("options", { kind = "settings" }) end
function More:onAppChanged(reason)
    if not Kit.quietChange(reason) then self:refresh() end
end

return More
