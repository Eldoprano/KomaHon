-- App:needNetwork with Wi-Fi off does not block and cannot get stuck. Run via
-- run.py.
--  * it returns at once with a toast; the connection starts afterwards;
--  * no modal message is up while connecting;
--  * connected: "Wi-Fi connected", then the work runs;
--  * the asking screen closed meanwhile: its work is dropped (declined runs),
--    queue work still runs;
--  * longer than App.WIFI_TIMEOUT or failing: "Could not connect to Wi-Fi",
--    every state and timer gone, a late connection changes nothing;
--  * a second tap while connecting starts no second connection;
--  * closing the network list ends the attempt.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "need-network-async")
local app, check = H.app, H.check
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
UIManager.forceRePaint = function() end

local wifi, connected = false, false
NetworkMgr.isWifiOn = function() return wifi end
NetworkMgr.isConnected = function() return connected end
local function online() wifi, connected = true, true end
local function offline() wifi, connected = false, false end
app.online = nil

local toasts, said, enabled = {}, {}, {}
app.toast = function(_, text) toasts[#toasts + 1] = text end
app.message = function(_, text) said[#said + 1] = text end
Device.hasWifiToggle = function() return true end
local enable_result = true
NetworkMgr.enableWifi = function(_, cb) enabled[#enabled + 1] = cb; return enable_result end
NetworkMgr.runWhenConnected = function() error("must not be used on a Kobo") end
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
G_reader_settings:delSetting("wifi_enable_action")

local function reset()
    offline(); toasts, said, enabled = {}, {}, {}; enable_result = true
    if app.net then app:netFail(app.net) end
    toasts, said = {}, {}
end
-- A modal message (no timeout) on screen: what must never be there.
local function modal_up()
    for _, w in ipairs(UIManager._window_stack) do
        local widget = w.widget
        if widget and type(widget.text) == "string" and not widget.timeout and not widget.toast then return widget.text end
    end
end
local function last(t) return t[#t] end

-- Returns at once, work later.
reset()
local ran, declined = 0, 0
local ret = app:needNetwork(function() ran = ran + 1 end, { declined = function() declined = declined + 1 end })
check(ran == 0 and #enabled == 0, "returns at once: nothing ran, Wi-Fi not touched yet")
check(last(toasts) == "Wi-Fi is off. Connecting…", "short toast")
check(app.net ~= nil and H.scheduled(app.net.timer), "a time limit is scheduled")
check(modal_up() == nil, "no modal message while connecting")
H.pump()
check(#enabled == 1 and modal_up() == nil, "Wi-Fi turned on in the background, still no modal")
online(); enabled[1]()
check(ran == 1 and declined == 0 and last(toasts) == "Wi-Fi connected", "connected: toast, then the work")
check(app.net == nil, "state cleared")
enabled[1]()
check(ran == 1, "a second connected callback does nothing")

-- Screen closed meanwhile: the screen's work is dropped, declined runs.
reset()
local screen = app:open("downloads")
ran, declined = 0, 0
app:needNetwork(function() ran = ran + 1 end, { declined = function() declined = declined + 1 end })
H.pump()
app:pop()
check(screen.closed, "the asking screen was closed")
online(); enabled[1]()
check(ran == 0 and declined == 1, "its loading work is dropped and declined resets the state")
check(app.net == nil, "state cleared")

-- Queue work still runs when the screen is gone.
reset()
screen = app:open("downloads")
local started = 0
app:needNetwork(function() started = started + 1 end, { queue = true })
H.pump()
app:pop()
online(); enabled[1]()
check(started == 1, "queue work runs although the screen was closed")

-- Timeout cleans up.
reset()
ran, declined = 0, 0
app:needNetwork(function() ran = ran + 1 end, { declined = function() declined = declined + 1 end })
H.pump()
local timer = app.net.timer
H.pump(timer)
check(last(toasts) == "Could not connect to Wi-Fi", "toast after the time limit")
check(ran == 0 and declined == 1, "the work is dropped and declined runs")
check(app.net == nil and not H.scheduled(timer) and modal_up() == nil and #said == 0, "no state, timer or modal left")
online(); enabled[1]()
check(ran == 0, "a connection that comes too late does not run stale work")
offline()
app:needNetwork(function() ran = ran + 1 end)
H.pump()
check(#enabled == 2, "the reader can try again")
online(); enabled[2]()
check(ran == 1, "and it works")

-- Failing outright.
reset()
enable_result = false
declined = 0
app:needNetwork(function() ran = 99 end, { declined = function() declined = declined + 1 end })
H.pump()
check(last(toasts) == "Could not connect to Wi-Fi" and declined == 1 and app.net == nil and modal_up() == nil,
    "Wi-Fi did not come up: toast, declined, no state, no modal")
check(ran ~= 99, "the work did not run")

-- Double tap: one connection, the latest work.
reset()
local a, b = 0, 0
app:needNetwork(function() a = a + 1 end)
app:needNetwork(function() b = b + 1 end)
check(last(toasts) == "Still connecting…", "second tap: 'Still connecting…'")
H.pump()
check(#enabled == 1, "one connection only")
online(); enabled[1]()
check(a == 0 and b == 1, "the latest work runs once")
check(app.net == nil, "state cleared")

-- Work of two screens while connecting: the replaced one is told.
reset()
local first_screen = app:open("downloads")
local d1 = 0
app:needNetwork(function() end, { declined = function() d1 = d1 + 1 end })
local second_screen = app:open("downloads")
local ran2 = 0
app:needNetwork(function() ran2 = ran2 + 1 end)
check(d1 == 1, "work of another screen that is replaced is declined")
H.pump()
online(); enabled[1]()
check(ran2 == 1, "the latest runs")
app:pop(); app:pop()

-- The network list closed without connecting ends the attempt.
reset()
declined = 0
app:needNetwork(function() ran = 77 end, { declined = function() declined = declined + 1 end })
H.pump()
local closed = false
app.wifi_list = { closed = false }
app:netListClosed()
check(app.net == nil and declined == 1 and last(toasts) == "Could not connect to Wi-Fi",
    "closing the list: attempt over, state dropped")
check(ran ~= 77, "work not run")

-- A list left up when the time runs out is closed.
reset()
app:needNetwork(function() end)
H.pump()
local closes = 0
local real_close = UIManager.close
local fake_list = { closed = false }
app.wifi_list = fake_list
UIManager.close = function(_, w) if w == fake_list then closes = closes + 1 else return real_close(UIManager, w) end end
app:netFail(app.net)
UIManager.close = real_close
check(closes == 1 and app.wifi_list == nil, "the open network list is closed with the attempt")

-- Already online: runs at once, no toast.
reset()
online()
local direct = 0
toasts = {}
app:needNetwork(function() direct = direct + 1 end)
check(direct == 1 and #toasts == 0 and app.net == nil, "online: at once, no toast")

print("need_network_async: " .. H.count .. " checks passed")
os.exit(0)
