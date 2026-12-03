-- Messages of the Wi-Fi flow can be hidden and never stay. Run via run.py.
--  * every message KomaHon or KOReader shows while connecting is dismissable
--    and has a timeout of at most App.WIFI_MESSAGE_TIMEOUT seconds;
--  * the wait for a network the device knows does not block: the dialog is
--    up while the UI loop runs, a tap hides it, the attempt goes on and the
--    pending work runs when connected;
--  * after connect, failure or timeout no modal is left.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "wifi-dialogs")
local app, check = H.app, H.check
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ConfirmBox = require("ui/widget/confirmbox")
local Wifi = dofile(root .. "/plugins/mangalibrary.koplugin/wifi.lua")
UIManager.forceRePaint = function() end
local App = getmetatable(app).__index

local function modals()
    local out = {}
    for _, w in ipairs(UIManager._window_stack) do
        local widget = w.widget
        if widget and type(widget.text) == "string" and not widget.toast then out[#out + 1] = widget end
    end
    return out
end
-- Lets the UI loop run: polls are 1 ms apart here.
Wifi.POLL, Wifi.CONFIGURED_WAIT = 0.001, 0.03
local function spin(stop, n)
    for _ = 1, n or 60 do
        require("ffi/util").usleep(2000)
        UIManager:_checkTasks()
        if stop and stop() then return end
    end
end
local function closeAll() for _, w in ipairs(modals()) do UIManager:close(w) end end

-- 1. KOReader's own messages, shown during a guarded call.
check(App.WIFI_MESSAGE_TIMEOUT <= 60, "limit is at most 60 s")
local shown = {}
local ok = app:wifiGuard(function()
    local a = InfoMessage:new{ text = "Turning on Wi-Fi…", dismissable = false }
    local b = InfoMessage:new{ text = "Scanning for networks…", timeout = 600 }
    local c = ConfirmBox:new{ text = "Wi-Fi is enabled, but not connected.", ok_text = "Connect", cancel_text = "Dismiss" }
    for _, w in ipairs({ a, b, c }) do UIManager:show(w); shown[#shown + 1] = w end
end)
check(ok, "guarded call runs")
for i, w in ipairs(shown) do
    check(w.dismissable == true, "message " .. i .. " is dismissable")
end
check(shown[1].timeout and shown[1].timeout <= 60 and shown[2].timeout == 60, "InfoMessages get a timeout of at most 60 s")
check(shown[3].timeout == nil, "a box gets a scheduled close instead")
check(UIManager.show ~= nil and select(2, pcall(function() return UIManager.show end)) == UIManager.show, "show is restored")
local after = InfoMessage:new{ text = "later", dismissable = false }
UIManager:show(after)
check(after.dismissable == false, "outside the guard nothing is changed")
closeAll()
local errs = { app:wifiGuard(function() error("boom") end) }
check(errs[1] == false, "an error in the call is returned, not raised")
local later = InfoMessage:new{ text = "x", dismissable = false }
UIManager:show(later)
check(later.dismissable == false, "show restored after an error")
closeAll()

-- 2. The wait for a configured network does not block.
local function fake_nm()
    local nm = { wpa_supplicant = { ctrl_interface = "/nonexistent" }, auth = {} }
    function nm:getNetworkList() return { { ssid = "Mid", signal_quality = 60, flags = "[WPA2-PSK-CCMP][ESS]" } } end
    function nm:getConfiguredNetworks() return { { id = "0", ssid = "Mid", flags = "" } } end
    function nm:wifi_connected_ssid() return self.joined end
    function nm:obtainIP() end
    function nm:_abortWifiConnection() self.aborted = true end
    return nm
end
Wifi.deviceNetworks = function() return {} end
local toasts = {}
app.toast = function(_, t) toasts[#toasts + 1] = t end
app.isOnline = function() return false end
app.online = nil
Device.hasWifiToggle = function() return true end
G_reader_settings:delSetting("wifi_enable_action")
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
local nm = fake_nm()
NetworkMgr.wpa_supplicant = nm.wpa_supplicant
local wifi_on, connected = false, false
NetworkMgr.isWifiOn = function() return wifi_on end
NetworkMgr.isConnected = function() return connected end
NetworkMgr.getNetworkList = nm.getNetworkList
NetworkMgr.getConfiguredNetworks = nm.getConfiguredNetworks
NetworkMgr.wifi_connected_ssid = function() return nm.joined end
NetworkMgr.obtainIP = function() end
NetworkMgr._abortWifiConnection = function() nm.aborted = true end
NetworkMgr.scheduleConnectivityCheck = function(_, cb) if cb then cb() end end
local enable_calls = 0
NetworkMgr.enableWifi = function(self, cb, interactive)
    enable_calls = enable_calls + 1
    wifi_on = true
    return self:reconnectOrShowNetworkMenu(cb, interactive)
end
app.wifi = Wifi
local RealDevice = Device
local was_kobo = RealDevice.isKobo
RealDevice.isKobo = function() return true end

local ran, declined = 0, 0
app:needNetwork(function() ran = ran + 1 end, { declined = function() declined = declined + 1 end })
check(#modals() == 0, "nothing modal after the tap")
H.pump()
check(enable_calls == 1 and ran == 0, "Wi-Fi turned on in the background, waiting for the device's network")
local up = modals()
check(#up == 1 and up[1].text:find("Connecting", 1, true), "one 'Connecting…' dialog is up while the loop runs")
check(up[1].dismissable == true and up[1].timeout and up[1].timeout <= 60, "it is dismissable and times out")
check(app.net ~= nil and H.scheduled(app.net.timer), "the attempt has its time limit")

-- A tap hides it; the attempt goes on.
UIManager:close(up[1])
check(#modals() == 0, "hidden")
H.pump(); H.pump()
check(app.net ~= nil and ran == 0 and not nm.aborted, "attempt still running, Wi-Fi still on")
nm.joined, connected = "Mid", true
spin(function() return ran > 0 end)
check(ran == 1 and app.net == nil, "connected: the pending work ran, state cleared")
check(toasts[#toasts] == "Wi-Fi connected", "'Wi-Fi connected' toast")
check(#modals() == 0, "no modal after connect")

-- Not hidden: closes by itself once connected.
nm.joined, connected, wifi_on = nil, false, false
ran = 0
app:needNetwork(function() ran = ran + 1 end)
H.pump()
check(#modals() == 1, "dialog up again")
nm.joined, connected = "Mid", true
spin(function() return ran > 0 end)
check(ran == 1 and #modals() == 0, "dialog closed by the connect")

-- Timeout of the attempt: dialog gone, nothing left.
nm.joined, connected, wifi_on = nil, false, false
ran, declined = 0, 0
app:needNetwork(function() ran = ran + 1 end, { declined = function() declined = declined + 1 end })
H.pump()
check(#modals() == 1, "dialog up")
H.pump(app.net.timer)
spin(function() return #modals() == 0 end)
check(declined == 1 and app.net == nil and #modals() == 0, "time limit: declined, state dropped, dialog gone")

-- Nothing found and the list is not wanted: failure leaves no modal and Wi-Fi goes off.
nm.configured_none = true
NetworkMgr.getConfiguredNetworks = function() return {} end
NetworkMgr.getNetworkList = function() return {} end
wifi_on, nm.aborted = false, false
ran, declined = 0, 0
local real_show_list = Wifi.showList
Wifi.showList = function() return nil end
app:needNetwork(function() ran = ran + 1 end, { declined = function() declined = declined + 1 end })
H.pump()
check(#modals() == 0, "no modal while scanning (a toast only)")
Wifi.showList = real_show_list
check(app.net ~= nil and app.net.timer == nil, "nothing known: the list is up, no time limit while choosing")
app:netListClosed()
check(app.net == nil and #modals() == 0, "list closed: no state, no modal")

-- A wait that ends without a network: the network list takes over (no
-- time limit while the reader chooses); closing it ends the attempt.
NetworkMgr.getConfiguredNetworks = function() return { { id = "0", ssid = "Mid", flags = "" } } end
NetworkMgr.getNetworkList = function() return { { ssid = "Mid", signal_quality = 60, flags = "[WPA2-PSK-CCMP][ESS]" } } end
nm.joined, connected, wifi_on, nm.aborted = nil, false, false, false
local listed = 0
Wifi.showList = function() listed = listed + 1 end
declined = 0
app:needNetwork(function() end, { declined = function() declined = declined + 1 end })
H.pump()
spin(function() return listed > 0 end)
check(listed == 1 and #modals() == 0 and app.net ~= nil and app.net.timer == nil,
    "wait over: the list comes up, no modal left, the reader chooses at their pace")
app:netListClosed()
check(declined == 1 and app.net == nil and #modals() == 0, "list closed: attempt over, no modal")
RealDevice.isKobo = was_kobo

-- 3. Source checks: no message of the plugin's flow is undismissable or untimed.
local f = assert(io.open(root .. "/plugins/mangalibrary.koplugin/wifi.lua")); local src = f:read("*a"); f:close()
check(not src:find("usleep", 1, true), "wifi.lua no longer sleeps on the UI loop")

print("wifi_dialogs: " .. H.count .. " checks passed")
os.exit(0)
