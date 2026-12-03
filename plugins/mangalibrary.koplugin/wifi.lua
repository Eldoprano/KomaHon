-- Connecting to Wi-Fi from KomaHon (App:connectWifi).
--
-- KOReader's own way (NetworkMgr:reconnectOrShowNetworkMenu) only tries the
-- networks saved in KOReader (settings/network.lua) and then shows its list,
-- which stays open after a connect. Here, while KomaHon turns Wi-Fi on:
--  1. a network wpa_supplicant is already connected to is used;
--  2. networks wpa_supplicant has in its own configuration (on a Kobo the
--     ones the Kobo software saved) are enabled and given a few seconds;
--  3. the networks the reader already uses are tried, strongest first:
--     KOReader's saved ones, and on a Kobo the ones in the wpa_supplicant
--     configuration file the Kobo software writes (read only to connect;
--     passwords are never shown, logged or copied to KOReader's list);
--  4. otherwise KomaHon's network list (ui/wifi.lua) comes up: known
--     networks first, then by signal, a few per page; it closes by itself
--     once connected.
-- The parsing and ordering below need no device and are tested on a PC.
local Wifi = {}

-- The file enable-wifi.sh hands to wpa_supplicant, in its order: Kobo
-- firmware 5 keeps it on the user partition, older firmware in /etc.
Wifi.CONF_PATHS = { "/mnt/onboard/.kobo/wpa_supplicant.conf", "/etc/wpa_supplicant/wpa_supplicant.conf" }
Wifi.PER_PAGE = 7
-- How long wpa_supplicant gets to join a network from its own configuration.
Wifi.CONFIGURED_WAIT = 12

local function log(...)
    local ok, logger = pcall(require, "logger")
    if ok then logger.info("mangalibrary: wifi:", ...) end
end

local function unhex(s)
    if not s or #s % 2 ~= 0 or s:find("[^%x]") then return nil end
    return (s:gsub("%x%x", function(b) return string.char(tonumber(b, 16)) end))
end

-- wpa_supplicant's P"..." strings: printf escapes.
local ESC = { n = "\n", r = "\r", t = "\t", e = "\27", ["\\"] = "\\", ['"'] = '"' }
local function unprintf(s)
    local out, i = {}, 1
    while i <= #s do
        local c = s:sub(i, i)
        if c == "\\" and i < #s then
            local e = s:sub(i + 1, i + 1)
            local hex = e == "x" and s:sub(i + 2, i + 3):match("^%x%x$")
            if hex then out[#out + 1] = string.char(tonumber(hex, 16)); i = i + 4
            else out[#out + 1] = ESC[e] or ("\\" .. e); i = i + 2 end
        else
            out[#out + 1] = c; i = i + 1
        end
    end
    return table.concat(out)
end

-- A value of wpa_supplicant.conf: "text", P"escaped text" or hex.
local function value(raw)
    raw = raw:match("^%s*(.-)%s*$")
    local quoted = raw:match('^"(.*)"$')
    if quoted then return quoted, true end
    local printf = raw:match('^P"(.*)"$')
    if printf then return unprintf(printf), true end
    return raw, false
end

--- The network blocks of a wpa_supplicant.conf text. Each:
-- { ssid, psk (64 hex digits) or passphrase, open, wep, disabled, priority }.
-- Blocks without an SSID are left out.
function Wifi.parseConf(text)
    local out = {}
    local cur
    for line in tostring(text or ""):gmatch("[^\r\n]+") do
        line = line:match("^%s*(.-)%s*$")
        if line == "" or line:sub(1, 1) == "#" then -- luacheck: ignore 542
        elseif not cur and line:match("^network%s*=%s*{") then
            cur = {}
        elseif cur and line == "}" then
            local net = { priority = tonumber(cur.priority) or 0, disabled = cur.disabled == "1" }
            if cur.ssid then
                local v, quoted = value(cur.ssid)
                net.ssid = quoted and v or unhex(v)
            end
            if cur.psk then
                local v, quoted = value(cur.psk)
                if quoted then net.passphrase = v
                elseif #v == 64 and not v:find("[^%x]") then net.psk = v:lower() end
            end
            local mgmt = cur.key_mgmt and value(cur.key_mgmt) or nil
            if mgmt == "NONE" then
                if cur.wep_key0 or cur.wep_key1 or cur.wep_key2 or cur.wep_key3 then net.wep = true
                else net.open = true end
            end
            if net.ssid and net.ssid ~= "" then out[#out + 1] = net end
            cur = nil
        elseif cur then
            local key, rest = line:match("^([%w_]+)%s*=(.*)$")
            if key then cur[key] = rest end
        end
    end
    return out
end

--- What to give wpa_supplicant for a network from the configuration file:
-- the 64-digit key (made from the passphrase the way wpa_supplicant does),
-- or "" for an open network. nil when there is nothing usable.
function Wifi.keyFor(net)
    if net.open then return "" end
    if net.wep then return nil end
    if net.psk then return net.psk end
    local pass = net.passphrase
    if not pass or #pass < 8 or #pass > 63 then return nil end
    local ok, hex = pcall(function()
        local crypto = require("ffi/crypto")
        return require("ffi/sha2").bin_to_hex(crypto.pbkdf2_hmac_sha1(pass, net.ssid, 4096, 32))
    end)
    return ok and hex or nil
end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

--- Networks the Kobo software saved, by SSID ({} elsewhere or when the
-- file cannot be read). Only the number found is logged.
function Wifi.deviceNetworks(device)
    local ok, Device = pcall(function() return device or require("device") end)
    if not (ok and Device.isKobo and Device:isKobo()) then return {} end
    for _, path in ipairs(Wifi.CONF_PATHS) do
        local text = read_file(path)
        if text then
            local map, n = {}, 0
            for _, net in ipairs(Wifi.parseConf(text)) do
                local old = map[net.ssid]
                if not old or net.priority > old.priority then
                    if not old then n = n + 1 end
                    map[net.ssid] = net
                end
            end
            log(n .. " network(s) saved by the device")
            return map
        end
    end
    return {}
end

-- SSIDs as wpa_cli prints them (\xNN for bytes outside ASCII), as
-- KOReader's wpa_supplicant backend decodes them.
function Wifi.decodeSSID(ssid)
    local decoded = tostring(ssid or ""):gsub("%f[\\]\\x(%x%x)", function(b)
        local c = string.char(tonumber(b, 16))
        return c == "\\" and "\\\\" or c
    end)
    return (decoded:gsub("\\\\", "\\"))
end

--- Marks each scanned network: `known` = "koreader" (saved in KOReader),
-- "device" (saved by the Kobo software, with a usable key) or nil.
function Wifi.markKnown(list, device)
    for _, n in ipairs(list) do
        if n.password or n.psk then n.known = "koreader"
        elseif device and n.ssid and device[n.ssid] and Wifi.keyFor(device[n.ssid]) then n.known = "device"
        else n.known = nil end
    end
    return list
end

--- The list in the order it is shown and tried: connected, then known,
-- then strongest signal (name as the tie-break). Sorts in place.
function Wifi.order(list)
    table.sort(list, function(a, b)
        if (a.connected and true or false) ~= (b.connected and true or false) then return a.connected and true or false end
        if (a.known and true or false) ~= (b.known and true or false) then return a.known and true or false end
        local qa, qb = tonumber(a.signal_quality) or 0, tonumber(b.signal_quality) or 0
        if qa ~= qb then return qa > qb end
        return tostring(a.ssid or "") < tostring(b.ssid or "")
    end)
    return list
end

--- Several entries for one SSID (access points of one network): the
-- strongest stays.
function Wifi.unique(list)
    local best, order = {}, {}
    for _, n in ipairs(list) do
        local key = n.ssid or ""
        local old = best[key]
        if not old then order[#order + 1] = key; best[key] = n
        elseif (n.connected and not old.connected)
            or ((n.connected and true or false) == (old.connected and true or false)
                and (tonumber(n.signal_quality) or 0) > (tonumber(old.signal_quality) or 0)) then
            best[key] = n
        end
    end
    local out = {}
    for _, key in ipairs(order) do out[#out + 1] = best[key] end
    return out
end

--- Page `page` (1-based) of `list`, `per` per page. Returns the items and
-- the number of pages.
function Wifi.page(list, page, per)
    per = per or Wifi.PER_PAGE
    local total = math.max(1, math.ceil(#list / per))
    page = math.max(1, math.min(page or 1, total))
    local out = {}
    for i = (page - 1) * per + 1, math.min(#list, page * per) do out[#out + 1] = list[i] end
    return out, total, page
end

--- 0-4 bars for a signal quality in percent.
function Wifi.bars(quality)
    quality = tonumber(quality) or 0
    if quality > 80 then return 4 elseif quality > 55 then return 3
    elseif quality > 30 then return 2 elseif quality > 5 then return 1 end
    return 0
end

function Wifi.secured(n)
    return n.flags ~= nil and tostring(n.flags):find("WPA") ~= nil
end

-- Device side ------------------------------------------------------------------------
local function ui() return require("ui/uimanager"), require("ui/widget/infomessage") end

-- Every message here hides on a tap or back and goes by itself after at
-- most Wifi.MESSAGE_TIMEOUT seconds; hiding one never stops a connection.
Wifi.MESSAGE_TIMEOUT = 60
-- A note while a call that cannot be interrupted runs (a scan, joining a
-- network, a few seconds): a toast, not a modal message.
local function show_info(text)
    local UIManager, InfoMessage = ui()
    local info = InfoMessage:new{ text = text, timeout = 5, toast = true, dismissable = true }
    UIManager:show(info)
    pcall(UIManager.forceRePaint, UIManager)
    return function() UIManager:close(info) end
end

-- wpa_supplicant's state through its control socket (nil when there is none).
local function wpa_client(nm)
    if not (nm.wpa_supplicant and nm.wpa_supplicant.ctrl_interface) then return nil end
    local ok, WpaClient = pcall(require, "lj-wpaclient/wpaclient")
    if not ok then return nil end
    local wcli = WpaClient.new(nm.wpa_supplicant.ctrl_interface)
    return wcli
end

--- Connected (wpa_state COMPLETED): the SSID, else nil.
function Wifi.connectedSSID(nm)
    if nm.wifi_connected_ssid then return nm:wifi_connected_ssid() end -- tests
    local wcli = wpa_client(nm)
    if not wcli then return nil end
    local ok, nw = pcall(wcli.getConnectedNetwork, wcli)
    wcli:close()
    return ok and nw and Wifi.decodeSSID(nw.ssid) or nil
end

--- Scan (twice when the first scan is empty, as KOReader does). Returns the
-- list (one entry per SSID) or nil and an error text.
function Wifi.scan(nm)
    local close = show_info("Scanning for networks…")
    local ok, list, err = pcall(nm.getNetworkList, nm)
    if ok and list and #list == 0 then ok, list, err = pcall(nm.getNetworkList, nm) end
    close()
    if not ok then return nil, tostring(list) end
    if not list then return nil, err or "Could not scan for networks" end
    return Wifi.unique(list)
end

Wifi.PENDING = "pending"
-- How often the wait for a configured network looks at wpa_supplicant.
Wifi.POLL = 0.25

--- Networks wpa_supplicant has in its own configuration and that are in
-- range: enabled (the Kobo software may leave them disabled) and given
-- Wifi.CONFIGURED_WAIT seconds. Returns the SSID it joined, and the SSIDs
-- it was given (not tried again). When it has to wait it returns
-- Wifi.PENDING at once and calls `later(ssid, given)` when the wait is
-- over: the wait polls on the UI loop (it does not block it), a dialog
-- says so and hides on a tap or back without ending the wait. `alive()`
-- (optional) false stops the wait without calling `later`.
function Wifi.tryConfigured(nm, list, later, alive)
    local ok, configured = pcall(nm.getConfiguredNetworks, nm)
    if not ok or type(configured) ~= "table" or #configured == 0 then return nil, {} end
    local in_range = {}
    for _, n in ipairs(list) do if n.ssid then in_range[n.ssid] = true end end
    local given, ids = {}, {}
    for _, c in ipairs(configured) do
        local ssid = Wifi.decodeSSID(c.ssid)
        if in_range[ssid] then
            given[ssid] = true
            if tostring(c.flags or ""):find("DISABLED", 1, true) then ids[#ids + 1] = c.id end
        end
    end
    if next(given) == nil then return nil, given end
    if #ids > 0 then
        local wcli = wpa_client(nm)
        if wcli then
            for _, id in ipairs(ids) do pcall(wcli.enableNetworkByID, wcli, id) end
            wcli:close()
        end
    end
    log("waiting for a network the device knows")
    local ssid = Wifi.connectedSSID(nm)
    if ssid or not later then return ssid, given end
    local UIManager, InfoMessage = ui()
    local info = InfoMessage:new{ text = "Connecting…\n\nTap to hide this; it keeps connecting.",
        dismissable = true, timeout = Wifi.CONFIGURED_WAIT + 2 }
    UIManager:show(info)
    local polls = 0
    local function step()
        if alive and not alive() then return UIManager:close(info) end
        polls = polls + 1
        local joined = Wifi.connectedSSID(nm)
        if joined or polls >= Wifi.CONFIGURED_WAIT / Wifi.POLL then
            UIManager:close(info)
            return later(joined, given)
        end
        UIManager:scheduleIn(Wifi.POLL, step)
    end
    UIManager:scheduleIn(Wifi.POLL, step)
    return Wifi.PENDING
end

--- Join `n` (a scanned network): with its KOReader password or with the key
-- from the device's file. True on success.
function Wifi.join(nm, n, device)
    local net = n
    if n.known == "device" then
        local key = Wifi.keyFor(device[n.ssid])
        if not key then return false end
        -- A copy: the key is never written to KOReader's saved networks
        -- (authenticateNetwork only saves when it has to make the key).
        net = { ssid = n.ssid, bssid = n.bssid, flags = n.flags }
        if key == "" then net.password = "" else net.psk = key end
    end
    local close = show_info("Connecting to " .. tostring(n.ssid) .. "…")
    local ok, success, msg = pcall(nm.authenticateNetwork, nm, net)
    close()
    if ok and success then
        n.connected = true
        n.wpa_supplicant_id = net.wpa_supplicant_id
        return true
    end
    log("joining a known network failed:", ok and tostring(msg) or tostring(success))
    return false, ok and msg or nil
end

--- Connected to `ssid`: address, KOReader's own bookkeeping, callback.
function Wifi.finish(nm, ssid, complete_callback, quiet)
    pcall(nm.obtainIP, nm)
    nm.lease_ssid = ssid
    if complete_callback then complete_callback() end
    if not quiet then
        local UIManager, InfoMessage = ui()
        UIManager:show(InfoMessage:new{ text = "Connected to " .. tostring(ssid or "Wi-Fi"), timeout = 2, toast = true })
    end
    return true
end

--- Stands in for NetworkMgr:reconnectOrShowNetworkMenu while KomaHon turns
-- Wi-Fi on. Returns true (connected), false (failed: KOReader turns Wi-Fi
-- off again) or nil (the network list is up and decides).
function Wifi.reconnect(app, nm, complete_callback, interactive)
    local list, err = Wifi.scan(nm)
    if not list then
        local UIManager, InfoMessage = ui()
        UIManager:show(InfoMessage:new{ text = tostring(err), timeout = 5, dismissable = true })
        return false
    end
    for _, n in ipairs(list) do
        if n.connected then return Wifi.finish(nm, n.ssid, complete_callback) end
    end
    local device = Wifi.deviceNetworks()
    Wifi.markKnown(list, device)
    Wifi.order(list)
    local function rest(ssid, given)
        if ssid then return Wifi.finish(nm, ssid, complete_callback) end
        for _, n in ipairs(list) do
            -- The device's own entries had their chance in tryConfigured.
            if n.known == "koreader" or (n.known and not given[n.ssid]) then
                if Wifi.join(nm, n, device) then return Wifi.finish(nm, n.ssid, complete_callback) end
            end
        end
        if not interactive then return false end
        Wifi.showList(app, nm, list, complete_callback, device)
        return nil
    end
    -- The wait for a configured network does not block: `rest` goes on
    -- when it is over (and `app.wifi_resume` hears how it ended).
    local net = app and app.net
    local ssid, given = Wifi.tryConfigured(nm, list, function(s_ssid, s_given)
        local result = rest(s_ssid, s_given)
        if app and app.wifiResumed then app:wifiResumed(net, result) end
    end, function() return not app or app.net == net end)
    if ssid == Wifi.PENDING then return Wifi.PENDING end
    return rest(ssid, given)
end

function Wifi.showList(app, nm, list, complete_callback, device)
    local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
    local Screen = dofile(HERE .. "ui/wifi.lua")
    local screen = Screen:new{ app = app, nm = nm, list = list, device = device or {},
        complete_callback = complete_callback, wifi = Wifi }
    app.wifi_list = screen -- closed again when the attempt times out
    require("ui/uimanager"):show(screen)
    return screen
end

return Wifi
