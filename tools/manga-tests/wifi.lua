-- Wi-Fi from KomaHon (wifi.lua, ui/wifi.lua, App:connectWifi): networks
-- saved by the Kobo software are read from wpa_supplicant.conf and joined
-- without asking; passwords never reach the screen, the log or KOReader's
-- saved list; the network list puts known networks first, then the
-- strongest, a few per page, and closes once connected. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "wifi")
local app, check = H.app, H.check
local Wifi = dofile(root .. "/plugins/mangalibrary.koplugin/wifi.lua")
local UIManager = require("ui/uimanager")
UIManager.forceRePaint = function() end

-- Everything logged, to check no secret is in it.
local logged = {}
local logger = require("logger")
for _, level in ipairs({ "info", "warn", "dbg", "err" }) do
    local orig = logger[level]
    logger[level] = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
        logged[#logged + 1] = table.concat(parts, " ")
        return orig(...)
    end
end

-- Parsing ------------------------------------------------------------------------
local SECRET = "hunter2-secret-pass"
local conf = table.concat({
    "ctrl_interface=/var/run/wpa_supplicant",
    "update_config=1",
    "# network={ ssid=\"Commented\" }",
    "network={",
    '\tssid="Home Net"',
    '\tpsk="' .. SECRET .. '"',
    "\tkey_mgmt=WPA-PSK",
    "\tpriority=2",
    "}",
    "network={",
    "  ssid=436166c3a9", -- "Café" in hex
    "  psk=" .. string.rep("ab", 32),
    "  disabled=1",
    "}",
    "network={",
    '  ssid=P"Quote\\"d\\x21"',
    "  key_mgmt=NONE",
    "}",
    "network={",
    '  ssid="Old WEP"',
    "  key_mgmt=NONE",
    "  wep_key0=0123456789",
    "}",
    "network={",
    "  psk=\"no ssid\"",
    "}",
    "network={",
    '  ssid="Home Net"',
    '  psk="older-password"',
    "  priority=1",
    "}",
}, "\n")
local nets = Wifi.parseConf(conf)
check(#nets == 5, "five networks with an SSID (got " .. #nets .. ")")
check(nets[1].ssid == "Home Net" and nets[1].passphrase == SECRET and nets[1].priority == 2, "quoted SSID and passphrase")
check(nets[2].ssid == "Café" and nets[2].psk == string.rep("ab", 32) and nets[2].disabled, "hex SSID, hex key, disabled")
check(nets[3].ssid == 'Quote"d!' and nets[3].open, "printf SSID, open network")
check(nets[4].wep and not nets[4].open and Wifi.keyFor(nets[4]) == nil, "WEP is not used")
check(Wifi.keyFor(nets[3]) == "" and Wifi.keyFor(nets[2]) == string.rep("ab", 32), "keys for open and hex networks")
-- IEEE 802.11i test vector: passphrase "password", SSID "IEEE".
check(Wifi.keyFor({ ssid = "IEEE", passphrase = "password" })
    == "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e", "key made like wpa_supplicant makes it")
check(Wifi.keyFor({ ssid = "x", passphrase = "short" }) == nil, "a too short passphrase is not used")
check(Wifi.decodeSSID("Caf\\xc3\\xa9") == "Café", "wpa_cli SSIDs are decoded")

-- Read from the device's file (only on a Kobo).
local conf_path = H.tmp .. "/wpa_supplicant.conf"
local f = assert(io.open(conf_path, "w")); f:write(conf); f:close()
Wifi.CONF_PATHS = { H.tmp .. "/missing.conf", conf_path }
local kobo = { isKobo = function() return true end }
local device = Wifi.deviceNetworks(kobo)
check(device["Home Net"] and device["Home Net"].passphrase == SECRET, "the higher priority entry wins")
check(device["Café"] and device['Quote"d!'], "all networks by SSID")
check(next(Wifi.deviceNetworks({ isKobo = function() return false end })) == nil, "nothing read on other devices")

-- Order, pages -----------------------------------------------------------------------
local function scanlist()
    return {
        { ssid = "Weak open", signal_quality = 20, flags = "[ESS]" },
        { ssid = "Strong", signal_quality = 90, flags = "[WPA2-PSK-CCMP][ESS]" },
        { ssid = "Strong", signal_quality = 40, flags = "[WPA2-PSK-CCMP][ESS]" },
        { ssid = "Home Net", signal_quality = 30, flags = "[WPA2-PSK-CCMP][ESS]" },
        { ssid = "Saved in KOReader", signal_quality = 10, flags = "[WPA2-PSK-CCMP][ESS]", password = "pw" },
        { ssid = "Mid", signal_quality = 60, flags = "[WPA2-PSK-CCMP][ESS]" },
    }
end
local list = Wifi.order(Wifi.markKnown(Wifi.unique(scanlist()), device))
check(#list == 5, "one entry per network name")
check(list[1].ssid == "Home Net" and list[1].known == "device", "a network the device knows comes first")
check(list[2].ssid == "Saved in KOReader" and list[2].known == "koreader", "then KOReader's saved ones")
check(list[3].ssid == "Strong" and list[3].signal_quality == 90 and list[4].ssid == "Mid", "then the strongest signal")
local many = {}
for i = 1, 16 do many[i] = { ssid = "N" .. i, signal_quality = i } end
local items, total, page = Wifi.page(many, 3, 7)
check(total == 3 and page == 3 and #items == 2, "pages of seven")
check(Wifi.bars(90) == 4 and Wifi.bars(40) == 2 and Wifi.bars(0) == 0, "signal bars")

-- Connecting -------------------------------------------------------------------------
-- A NetworkMgr with the wpa_supplicant backend, as on a Kobo.
local function fake_nm(scan)
    local nm = { wpa_supplicant = { ctrl_interface = "/nonexistent" }, auth = {}, saved = {}, deleted = {} }
    function nm:getNetworkList() return scan() end
    function nm:getConfiguredNetworks() return self.configured or {} end
    function nm:wifi_connected_ssid() return self.joined end
    function nm:authenticateNetwork(net)
        self.auth[#self.auth + 1] = { ssid = net.ssid, password = net.password, psk = net.psk }
        if net.password and #net.password > 0 and not net.psk then self.saved[#self.saved + 1] = net.ssid end
        local ok = self.accept and self.accept(net)
        if ok then self.joined = net.ssid end
        return ok and true or false, ok and "Authenticated" or "Failed to authenticate"
    end
    function nm:obtainIP() self.ip = true end
    function nm:saveNetwork(net) self.saved[#self.saved + 1] = net.ssid end
    function nm:deleteNetwork(net) self.deleted[#self.deleted + 1] = net.ssid end
    function nm:_abortWifiConnection() self.aborted = true end
    return nm
end
Wifi.deviceNetworks = function() return device end
local shown = {}
local orig_show = UIManager.show
UIManager.show = function(self, widget, ...)
    shown[#shown + 1] = widget
    return orig_show(self, widget, ...)
end

-- 1. The device knows "Home Net": joined with the key, nothing asked.
local nm = fake_nm(scanlist)
nm.accept = function(net) return net.ssid == "Home Net" end
local done = 0
local result = Wifi.reconnect(app, nm, function() done = done + 1 end, true)
check(result == true and done == 1 and nm.ip, "a network the device knows connects by itself")
check(nm.auth[1].ssid == "Home Net" and nm.auth[1].psk == Wifi.keyFor(device["Home Net"])
    and nm.auth[1].password == nil, "joined with the key, not the passphrase")
check(#nm.saved == 0, "nothing is written to KOReader's saved networks")
for _, w in ipairs(shown) do check(w.name ~= "mangalibrary_wifi", "no network list") end

-- 2. wpa_supplicant has it in its own list (disabled): enabled and waited for.
nm = fake_nm(scanlist)
nm.configured = { { id = "0", ssid = "Mid", flags = "[DISABLED]" } }
nm.joined = "Mid"
done = 0
result = Wifi.reconnect(app, nm, function() done = done + 1 end, true)
check(result == true and done == 1 and #nm.auth == 0, "a network from wpa_supplicant's own list needs no password")

-- 3. Nothing known answers: the list comes up, known first, a page at a time.
local function crowded()
    local l = scanlist()
    for i = 1, 12 do l[#l + 1] = { ssid = "Neighbour " .. i, signal_quality = 50 - i, flags = "[WPA2-PSK-CCMP][ESS]" } end
    return l
end
nm = fake_nm(crowded)
nm.accept = function(net) return net.ssid == "Strong" and net.password == "right one" end
done = 0
shown = {}
result = Wifi.reconnect(app, nm, function() done = done + 1 end, true)
check(result == nil and done == 0, "no known network answered: the list decides")
check(#nm.auth == 2, "both known networks were tried first (" .. #nm.auth .. ")")
local screen
for _, w in ipairs(shown) do if w.name == "mangalibrary_wifi" then screen = w end end
check(screen ~= nil, "the network list is shown")
local text = H.strings(screen)
check(not text:find(SECRET, 1, true) and not text:find("pw", 1, true), "no password on screen")
check(screen.per_page >= 5 and screen.per_page <= 7, "five to seven networks per page (" .. tostring(screen.per_page) .. ")")
check(screen.total_pages >= 2, "a long list has pages")
local first = text:find("Home Net", 1, true)
local strong = text:find("Strong", 1, true)
check(first and strong and first < strong, "known networks on top")
check(text:find("Saved on this device", 1, true) and text:find("Password needed", 1, true), "rows say what is needed")
local row_h
for _, h in ipairs(screen.hits) do if h.hold or h.w == screen.m.w then row_h = h.h; break end end
check(row_h and row_h >= require("device").screen:scaleBySize(64), "rows are large tap targets")
screen:goPage(2)
check(screen.page == 2 and H.strings(screen):find("Neighbour", 1, true), "the next page shows more networks")
screen:goPage(1)

-- A wrong password first: not kept.
local asked = {}
app.input = function(_, title, value, cb, opts)
    asked[#asked + 1] = { title = title, value = value, password = opts and opts.password }
    cb(#asked == 1 and "wrong" or "right one")
end
local messages = {}
app.message = function(_, msg) messages[#messages + 1] = msg end
H.tap(screen, "Strong")
check(#asked == 1 and asked[1].value == "" and asked[1].password, "the password is asked, hidden, empty")
check(nm.deleted[1] == "Strong" and messages[1]:find("Could not connect", 1, true), "a wrong password is not kept")
check(not screen.closed and done == 0, "the list stays for another try")
H.tap(screen, "Strong")
check(done == 1 and screen.closed and nm.ip, "connected: the list closes by itself and the work goes on")
check(not nm.aborted, "Wi-Fi stays on")

-- 4. Closed without connecting: Wi-Fi goes off again.
nm = fake_nm(crowded)
shown = {}
Wifi.reconnect(app, nm, function() end, true)
for _, w in ipairs(shown) do if w.name == "mangalibrary_wifi" then screen = w end end
screen:onBack()
check(screen.closed and nm.aborted, "closing the list ends the attempt")

-- 5. Not interactive: no list, KOReader turns Wi-Fi off.
nm = fake_nm(crowded)
check(Wifi.reconnect(app, nm, nil, false) == false, "non-interactive: failure, no list")

-- App:connectWifi uses this only for one enableWifi call.
local NetworkMgr = require("ui/network/manager")
local own = NetworkMgr.reconnectOrShowNetworkMenu
nm = nil
NetworkMgr.wpa_supplicant = { ctrl_interface = "/nonexistent" }
NetworkMgr.isWifiOn = function() return false end
local used
NetworkMgr.enableWifi = function(self, cb, interactive)
    used = self.reconnectOrShowNetworkMenu ~= own
    return self:reconnectOrShowNetworkMenu(cb, interactive)
end
NetworkMgr.getNetworkList = function() return scanlist() end
NetworkMgr.getConfiguredNetworks = function() return {} end
NetworkMgr.authenticateNetwork = function(_, net) return net.ssid == "Home Net", "x" end
NetworkMgr.obtainIP = function() end
local RealDevice = require("device")
local was_kobo = RealDevice.isKobo
RealDevice.isKobo = function() return true end
app.wifi = Wifi
local ran = 0
app.isOnline = function() return false end
app.toast = function() end
require("device").hasWifiToggle = function() return true end
G_reader_settings:delSetting("wifi_enable_action")
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
app:needNetwork(function() ran = ran + 1 end)
check(ran == 0 and not used, "the connection starts after the tap, not inside it")
H.pump()
check(used and NetworkMgr.reconnectOrShowNetworkMenu == own, "KomaHon's way for that call only")
RealDevice.isKobo = was_kobo
check(ran == 1, "the work runs once connected")

for _, line in ipairs(logged) do
    check(not line:find(SECRET, 1, true) and not line:find(string.rep("ab", 32), 1, true), "no secret in the log: " .. line)
end

print("wifi: " .. H.count .. " checks passed")
os.exit(0)
