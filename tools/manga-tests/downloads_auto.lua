-- Downloads that go on by themselves and show where they are:
--  * App:autoStartQueue (app opened, Wi-Fi connected, woke up): starts
--    unfinished work when online, retries passing failures (at most twice),
--    resumes a queue that paused itself for a full storage once there is
--    room, leaves a queue the reader paused alone, never asks for Wi-Fi;
--  * the library's status line (App:queueStatus) that opens the queue;
--  * Connect (App:online): KOReader's interactive Wi-Fi turn-on in the
--    background (network list when no known network answers), a toast when it
--    fails;
--  * Wi-Fi back on after sleep when it was on (App:onDeviceResume);
--  * the memory log timer stops while the plugin is idle.
-- Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "downloads-auto")
local app, check = H.app, H.check
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local q = app.queue

local wifi, connected = true, true
NetworkMgr.isWifiOn = function() return wifi end
NetworkMgr.isConnected = function() return connected end
local function offline() wifi, connected = false, false end
local function online() wifi, connected = true, true end

local said = {}
app.message = function(_, text) said[#said + 1] = text end

-- Status line ------------------------------------------------------------------
q.items = {}
check(app:queueStatus() == nil, "empty queue: no status line")
q.items = {
    { id = "1", status = "downloading", manga = { id = "m", title = "M" }, chapter = { id = "c1" }, source_id = "s" },
    { id = "2", status = "queued", manga = { id = "m", title = "M" }, chapter = { id = "c2" }, source_id = "s" },
    { id = "3", status = "queued", preload = true, manga = { id = "m", title = "M" }, chapter = { id = "c3" }, source_id = "s" },
    { id = "4", status = "done", manga = { id = "m", title = "M" }, chapter = { id = "c4" }, source_id = "s" },
}
q.worker = { item = q.items[1] }
check(app:queueStatus() == "Downloading · 2 left", "running: 'Downloading · 2 left' (preloads and done ones not counted)")
q.worker = nil
check(app:queueStatus() == "2 waiting to download", "not running yet: waiting")
offline()
check(app:queueStatus() == "Waiting for Wi-Fi · 2 left", "offline: waiting for Wi-Fi")
online()
q.paused, q.storage_full = true, true
check(app:queueStatus() == "Paused: storage full · 2 left", "storage full")
q.storage_full = nil
check(app:queueStatus() == "Downloads paused · 2 left", "paused by the reader")
q.paused = false

-- The library shows it under its title; a tap opens the queue.
q.worker = { item = q.items[1] }
app:showTab("library")
local lib = app:top()
check(H.strings(lib):find("Downloading · 2 left", 1, true), "the library shows the download line")
H.tap(lib, "Downloading · 2 left")
check(app:top().name == "mangalibrary_downloads", "tapping it opens the download queue")
app:pop()
q.worker = nil
q.items = {}
app:showTab("library")
check(not H.strings(app:top()):find("left", 1, true), "no queue work: no line")
-- Other tabs do not show it.
q.items = { { id = "9", status = "queued", manga = { id = "m" }, chapter = { id = "c" }, source_id = "s" } }
app:showTab("history")
check(not H.strings(app:top()):find("waiting to download", 1, true), "only the library shows the line")

-- The line is announced when it changes, a mere number at most once a minute.
app.shown_queue_status = nil
check(app:queueStatusChanged() == true, "first status: announced")
check(app:queueStatusChanged() == false, "unchanged: not announced")
q.items[2] = { id = "10", status = "queued", manga = { id = "m" }, chapter = { id = "c9" }, source_id = "s" }
check(app:queueStatusChanged() == false, "only the number changed within a minute: not announced")
app.shown_queue_status_at = os.time() - 61
check(app:queueStatusChanged() == true, "a minute later: announced")
q.items = {}
check(app:queueStatusChanged() == true, "queue empty: announced at once")

-- autoStartQueue ---------------------------------------------------------------
local started = 0
local real_start = q.start
q.start = function(self) started = started + 1; self.started = true end
q.items = { { id = "a", status = "queued", manga = { id = "m" }, chapter = { id = "a" }, source_id = "s" } }
offline()
check(app:autoStartQueue("test") == false and started == 0, "offline: nothing started, nothing asked")
online()
check(app:autoStartQueue("test") == true and started == 1, "online with work: started")
q.items = {}
check(app:autoStartQueue("test") == false and started == 1, "nothing to do: nothing started")

-- Passing failures are tried again, twice at most; others stay failed.
q.items = {
    { id = "f1", status = "failed", error = "Could not start download worker: fork failed: Cannot allocate memory",
      manga = { id = "m" }, chapter = { id = "f1" }, source_id = "s" },
    { id = "f2", status = "failed", error = "Source adapter is unavailable",
      manga = { id = "m" }, chapter = { id = "f2" }, source_id = "s" },
}
check(app:autoStartQueue("test") == true, "a passing failure: started")
check(q.items[1].status == "queued" and q.items[2].status == "failed", "fork failure retried, a real error not")
q.items[1].status, q.items[1].error = "failed", "Could not start download worker: fork failed"
app:autoStartQueue("test")
check(q.items[1].status == "queued", "second retry")
q.items[1].status, q.items[1].error = "failed", "Could not start download worker: fork failed"
app:autoStartQueue("test")
check(q.items[1].status == "failed", "no third retry")

-- Paused by the reader: stays paused. Paused for a full storage: resumes with room.
q.items = { { id = "p", status = "queued", manga = { id = "m" }, chapter = { id = "p" }, source_id = "s" } }
q:pause()
check(app.settings:readSetting("download_paused_reason") == "user", "pause reason kept: user")
started = 0
check(app:autoStartQueue("test") == false and q:isPaused() and started == 0, "paused by the reader: stays paused")
q:_storageFull(q.items[1], 1)
check(app.settings:readSetting("download_paused_reason") == "storage", "pause reason kept: storage")
-- The reason survives a restart.
local Queue = dofile(root .. "/plugins/mangalibrary.koplugin/queue.lua")
local q2 = Queue.new{ settings = app.settings, library = {}, sources = {} }
check(q2.paused and q2.storage_full, "after a restart the queue knows it paused for storage")
q.freeSpace = function() return 10 * 1024 * 1024 end
check(app:autoStartQueue("test") == false and q:isPaused(), "storage still full: stays paused")
q.freeSpace = function() return 4 * 1024 * 1024 * 1024 end
check(app:autoStartQueue("test") == true and not q:isPaused() and started == 1, "room again: resumed and started")
check(app.settings:readSetting("download_paused_reason") == nil, "reason cleared")
q.start = real_start

-- Opening the app starts the queue.
local opened = 0
local real_auto = app.autoStartQueue
app.autoStartQueue = function(_, why) if why == "app opened" then opened = opened + 1 end end
app:closeAll()
app:home()
check(opened == 1, "opening KomaHon starts unfinished downloads")
app:home()
check(opened == 2, "coming back to KomaHon too")
app.autoStartQueue = real_auto

-- Connect (App:online) -----------------------------------------------------------
app.online = nil -- the app's own
local confirms, enabled, prompted = {}, {}, {}
app.confirm = function(_, text, ok_text, ok_cb) confirms[#confirms + 1] = { text = text, ok = ok_cb } end
Device.hasWifiToggle = function() return true end
NetworkMgr.enableWifi = function(_, cb, interactive)
    enabled[#enabled + 1] = { cb = cb, interactive = interactive }
    return enabled.result
end
NetworkMgr.promptWifi = function(_, cb, long_press, interactive) prompted[#prompted + 1] = { cb = cb, interactive = interactive } end
NetworkMgr.runWhenConnected = function() error("must not be used on a Kobo") end
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
local real_repaint = UIManager.forceRePaint
UIManager.forceRePaint = function() end
local ran = 0
local function work() ran = ran + 1 end
G_reader_settings:delSetting("wifi_enable_action")

online()
app:online(work)
check(ran == 1 and #confirms == 0 and #enabled == 0, "online: runs at once")
local toasted = {}
app.toast = function(_, t) toasted[#toasted + 1] = t end
offline()
app:online(work)
check(#confirms == 0 and #enabled == 0 and toasted[#toasted] == "Wi-Fi is off. Connecting…",
    "Wi-Fi off: no question, nothing blocks, it says it is connecting")
H.pump()
check(#enabled == 1 and enabled[1].interactive == true,
    "KOReader's interactive turn-on in the background (network list on failure)")
online(); enabled[1].cb()
check(ran == 2 and toasted[#toasted] == "Wi-Fi connected", "the work runs once connected")
offline()
app:online(work, { asked = true }); H.pump()
check(#confirms == 0 and #enabled == 2 and enabled[2].interactive == true, "asked = true: the same, no question")
app:netFail(app.net)
G_reader_settings:saveSetting("wifi_enable_action", "turn_on")
app:online(work); H.pump()
check(#confirms == 0 and #enabled == 3, "KOReader set to turn on: no question")
app:netFail(app.net)
-- Turning on failed outright: a toast, no modal, nothing left behind.
said = {}
enabled.result = false
app:online(work); H.pump()
check(toasted[#toasted] == "Could not connect to Wi-Fi" and #said == 0 and app.net == nil,
    "failed: 'Could not connect to Wi-Fi' toast, no message box, state dropped")
enabled.result = nil
-- Wi-Fi on without an address: KOReader's interactive search, no prompt.
wifi, connected = true, false
local searched = {}
NetworkMgr.reconnectOrShowNetworkMenu = function(_, cb, interactive) searched[#searched + 1] = { cb = cb, interactive = interactive } end
app:online(work); H.pump()
check(#prompted == 0 and #searched == 1 and searched[1].interactive == true and #enabled == 4,
    "on, not connected: KOReader's interactive search, no prompt")
app:netFail(app.net)
-- KOReader still connecting (after wake-up): the work waits for it.
offline()
NetworkMgr.pending_connectivity_check = true
local before = #enabled
app:online(work); H.pump()
check(#enabled == before and app.net ~= nil, "already connecting: waits instead of starting another attempt")
NetworkMgr.pending_connectivity_check = nil
online()
local ran_before = ran
app:onNetworkConnected()
check(ran == ran_before + 1 and app.net == nil, "runs when the connection came")
-- KOReader set to "ignore" (Wi-Fi managed elsewhere): KOReader's own way.
G_reader_settings:saveSetting("wifi_enable_action", "ignore")
offline()
local own = 0
NetworkMgr.runWhenConnected = function() own = own + 1 end
app:online(work)
check(own == 1, "'ignore': KOReader's runWhenConnected")
app:netFail(app.net)
G_reader_settings:delSetting("wifi_enable_action")
UIManager.forceRePaint = real_repaint

-- Wi-Fi back on after sleep ------------------------------------------------------------
local restored = 0
NetworkMgr.restoreWifiAsync = function() restored = restored + 1 end
NetworkMgr.scheduleConnectivityCheck = function() end
Device.hasWifiRestore = function() return true end
app.autoStartQueue = function() end
app:showTab("library")
-- KOReader turns Wi-Fi off for sleep.
online()
Device.screen_saver_mode = true
app:onNetworkDisconnecting()
Device.screen_saver_mode = false
offline()
app:onDeviceResume()
check(restored == 1, "woke up: Wi-Fi was on before sleep, turned back on")
app:onDeviceResume()
check(restored == 1, "only once per sleep")
-- Turned off by the reader (not for sleep): stays off.
app:onNetworkDisconnecting()
app:onDeviceResume()
check(restored == 1, "Wi-Fi turned off by the reader: stays off after sleep")
-- Setting off.
app:setPref("wifi_after_sleep", false)
Device.screen_saver_mode = true; app:onNetworkDisconnecting(); Device.screen_saver_mode = false
app:onDeviceResume()
check(restored == 1, "setting off: stays off")
app:setPref("wifi_after_sleep", true)
-- KOReader restores it itself: not twice.
G_reader_settings:makeTrue("auto_restore_wifi"); NetworkMgr.wifi_was_on = true
Device.screen_saver_mode = true; app:onNetworkDisconnecting(); Device.screen_saver_mode = false
app:onDeviceResume()
check(restored == 1, "KOReader's own restore is on: left to it")
G_reader_settings:delSetting("auto_restore_wifi")
-- KomaHon not in use (ordinary book, file browser): not ours to decide.
app:closeAll()
Device.screen_saver_mode = true; app:onNetworkDisconnecting(); Device.screen_saver_mode = false
app:onDeviceResume()
check(restored == 1, "KomaHon not in use: left alone")

-- Memory log timer ------------------------------------------------------------------
local Memory = dofile(root .. "/plugins/mangalibrary.koplugin/memory.lua")
check(type(Memory.periodic) == "function", "memory timer set up")
local active = false
Memory.periodic_active = function() return active end
Memory.periodic_scheduled = true
Memory.periodic()
check(Memory.periodic_scheduled == false, "idle: the memory timer stops")
active = true
Memory.wakePeriodic()
check(Memory.periodic_scheduled == true, "in use again: it starts again")

print("downloads_auto: " .. H.count .. " checks passed")
os.exit(0)
