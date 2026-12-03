-- Wi-Fi network list (wifi.lua shows it when no known network answered):
-- known networks first, then by signal, a few large rows per page. A tap
-- connects (asking for the password of a new network); the list closes by
-- itself once connected. Closed without connecting, Wi-Fi goes off again.
-- Hold a network saved in KOReader to forget it or give a new password.
-- Passwords are never shown.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local UIManager = require("ui/uimanager")
local S = Kit.S

local WifiList = Kit.Screen:extend{ name = "mangalibrary_wifi" }

function WifiList:setup()
    self.page = 1
    self.on_back = function() self:close() end
end

function WifiList:rowLayout(top, bottom)
    local avail = bottom - top
    local per = math.max(1, math.min(self.wifi.PER_PAGE, math.floor(avail / S(64))))
    return per, math.min(math.floor(avail / per), S(96))
end

function WifiList:build()
    local m, Wifi = self.m, self.wifi
    local y = self:topBar{ title = "Wi-Fi networks", subtitle = "Tap a network to connect",
        back = function() self:close() end, close_icon = true,
        actions = { { icon = "refresh", cb = function() self:rescan() end } } }
    local bottom = m.h - m.pager_h
    local list = self.list or {}
    if #list == 0 then
        self:centerMessage("No networks found.", y, bottom - y,
            { icon = "wifi", button = "Scan again", cb = function() self:rescan() end })
        return
    end
    local per, row_h = self:rowLayout(y, bottom)
    local items, total, page = Wifi.page(list, self.page, per)
    self.page, self.total_pages, self.per_page = page, total, per
    for i, n in ipairs(items) do
        local ry = y + (i - 1) * row_h
        self:signal(n.signal_quality, m.pad, ry, row_h)
        local tx = m.pad + S(48)
        local tw = m.w - tx - m.pad
        local name = n.ssid and n.ssid ~= "" and n.ssid or "(hidden network)"
        local h1 = S(26)
        local gap = math.floor((row_h - h1 - S(20)) / 2)
        self:text(name, tx, ry + gap, tw, { size = 18, bold = n.known ~= nil, h = h1 })
        self:text(self:describe(n), tx, ry + gap + h1, tw, { size = 13, color = Kit.DARK, h = S(20) })
        self:hit(0, ry, m.w, row_h, function() self:connect(n) end,
            n.known == "koreader" and function() self:options(n) end or nil)
        self:rect(m.pad, ry + row_h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
    end
    self:pager(page, total, bottom, function(p) self:goPage(p) end)
end

function WifiList:describe(n)
    local parts = {}
    if n.known == "koreader" then parts[#parts + 1] = "Saved"
    elseif n.known == "device" then parts[#parts + 1] = "Saved on this device"
    elseif tostring(n.flags or ""):find("WEP") then parts[#parts + 1] = "WEP (not supported)"
    else parts[#parts + 1] = self.wifi.secured(n) and "Password needed" or "Open network" end
    if n.signal_quality then parts[#parts + 1] = "Signal " .. tostring(n.signal_quality) .. " %" end
    return table.concat(parts, " · ")
end

-- Four bars, the reached ones black.
function WifiList:signal(quality, x, y, row_h)
    local bars = self.wifi.bars(quality)
    local bw, gap, full = S(6), S(3), S(26)
    local base = y + math.floor((row_h + full) / 2)
    for i = 1, 4 do
        local h = math.floor(full * i / 4)
        self:rect(x + (i - 1) * (bw + gap), base - h, bw, h, i <= bars and Kit.BLACK or Kit.LIGHT)
    end
end

function WifiList:goPage(p)
    p = math.max(1, math.min(p, self.total_pages or 1))
    if p == self.page then return end
    self.page = p
    self:refresh("flashui")
end

function WifiList:rescan()
    local list = self.wifi.scan(self.nm)
    if not list then return self.app:message("Could not scan for networks.") end
    self.list = self.wifi.order(self.wifi.markKnown(list, self.device))
    for _, n in ipairs(self.list) do
        if n.connected then return self:connected(n) end
    end
    self.page = 1
    self:refresh()
end

function WifiList:connect(n)
    local Wifi = self.wifi
    if tostring(n.flags or ""):find("WEP") then
        return self.app:message("Networks with WEP encryption are not supported.")
    end
    if n.known then
        local ok, msg = Wifi.join(self.nm, n, self.device)
        if ok then return self:connected(n) end
        return self:failed(n, msg)
    end
    if not Wifi.secured(n) then
        n.password = ""
        local ok, msg = Wifi.join(self.nm, n, self.device)
        if ok then return self:connected(n) end
        n.password = nil
        return self:failed(n, msg)
    end
    self:askPassword(n)
end

function WifiList:askPassword(n, saved)
    self.app:input(n.ssid or "Wi-Fi", "", function(text)
        if text == "" then return end
        n.password, n.psk = text, nil
        -- authenticateNetwork saves it in KOReader's list (as KOReader's
        -- own Wi-Fi list does); a wrong password is not kept.
        local ok, msg = self.wifi.join(self.nm, n, self.device)
        if ok then
            n.known = "koreader"
            return self:connected(n)
        end
        if saved then pcall(self.nm.saveNetwork, self.nm, saved)
        else pcall(self.nm.deleteNetwork, self.nm, n) end
        n.password, n.psk = saved and saved.password, saved and saved.psk
        self:failed(n, msg)
    end, { password = true, hint = "Password", ok = "Connect" })
end

function WifiList:options(n)
    self.app:menu(n.ssid, {
        { text = "Connect", callback = function() self:connect(n) end },
        { text = "Enter a new password", callback = function()
            self:askPassword(n, { ssid = n.ssid, password = n.password, psk = n.psk, flags = n.flags })
        end },
        { text = "Forget this network", callback = function()
            pcall(self.nm.deleteNetwork, self.nm, n)
            n.password, n.psk, n.known = nil, nil, nil
            self.wifi.order(self.list)
            self:refresh()
        end },
    })
end

function WifiList:failed(n, msg)
    self.app:message("Could not connect to " .. tostring(n.ssid) .. (msg and (":\n" .. tostring(msg)) or "."))
end

function WifiList:connected(n)
    self.done = true
    UIManager:close(self)
    self.wifi.finish(self.nm, n.ssid, self.complete_callback)
end

function WifiList:close()
    UIManager:close(self)
end

function WifiList:onCloseWidget()
    Kit.Screen.onCloseWidget(self)
    if self.done or self.aborted then return end
    self.aborted = true
    if self.app.netListClosed then pcall(self.app.netListClosed, self.app) end
    -- Closed without connecting: this connection attempt is over and Wi-Fi
    -- goes off again (it would only drain the battery).
    local nm = self.nm
    if nm._abortWifiConnection then pcall(nm._abortWifiConnection, nm)
    elseif not nm.pending_connectivity_check then nm.pending_connection = false end
end

return WifiList
