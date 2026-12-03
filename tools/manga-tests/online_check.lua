-- The Wi-Fi question (app.lua isOnline/online): with Wi-Fi on and connected
-- nothing is asked, also when KOReader's host name look-up fails; with Wi-Fi
-- off KOReader is asked once and the work runs when it is connected.
-- Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "online-check")
local app, check = H.app, H.check
app.online = nil -- the app's own, not the harness's
check(type(app.online) == "function", "App:online is there")

local NetworkMgr = require("ui/network/manager")
local wifi, connected, lookups, asked = true, true, 0, {}
NetworkMgr.isWifiOn = function() return wifi end
NetworkMgr.isConnected = function() return connected end
-- KOReader's "online" is a host name look-up; here it always fails.
NetworkMgr.canResolveHostnames = function() lookups = lookups + 1; return false end
NetworkMgr.isOnline = function(self) return self:canResolveHostnames() end
NetworkMgr.beforeWifiAction = function(_, callback) asked[#asked + 1] = callback or false end

local ran = 0
local function work() ran = ran + 1 end

-- Connected, look-up failing: no question, no look-up.
check(app:isOnline() == true, "connected counts as online")
app:online(work)
check(ran == 1 and #asked == 0, "connected: runs at once, nothing asked")
check(lookups == 0, "no host name look-up")

-- Opening a source goes the same way.
local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
Fake.install(app, "stub")
app:open("source", { source = app.sources.stub })
check(#asked == 0, "opening a source asks nothing while connected")
app:pop()

-- Wi-Fi on without an address yet (still connecting): not online.
connected = false
check(app:isOnline() == false, "no address: not online")
-- Wi-Fi off: no question, a toast, and KOReader turns it on interactively (as
-- its Wi-Fi menu does); the work runs when it is connected.
wifi = false
check(app:isOnline() == false, "Wi-Fi off: not online")
require("device").hasWifiToggle = function() return true end
local confirmed, toasted = {}, {}
app.confirm = function(_, _, _, ok) confirmed[#confirmed + 1] = ok end
app.toast = function(_, text) toasted[#toasted + 1] = text end
NetworkMgr.enableWifi = function(_, callback) asked[#asked + 1] = callback; return true end
require("ui/uimanager").forceRePaint = function() end
app:online(work)
check(ran == 1 and #confirmed == 0 and toasted[1] == "Wi-Fi is off. Connecting…", "Wi-Fi off: no question, says it connects")
check(#asked == 0, "it returns at once: the connection starts in the background")
H.pump()
check(#asked == 1 and type(asked[1]) == "function", "turned on, with the work to run afterwards")
wifi, connected = true, true
asked[1]()
check(ran == 2 and toasted[#toasted] == "Wi-Fi connected", "the work runs once connected")

-- A platform whose network state cannot be read is offline, not a crash.
NetworkMgr.isWifiOn = function() error("no such interface") end
check(app:isOnline() == false, "an error reading the state reads as offline")

print("online_check: " .. H.count .. " checks passed")
os.exit(0)
