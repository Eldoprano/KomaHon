-- The Download queue screen: the play/pause button shows what is really
-- happening (Pause only while something downloads, otherwise Play, and one
-- press starts the waiting chapters), and opening the screen starts waiting
-- downloads by itself unless the reader paused them or Wi-Fi is off (opening
-- is not a network action: only Play/Retry connect). Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "downloads-queue-ui")
local app, check = H.app, H.check
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
ffiutil.terminateSubProcess = function() end
UIManager.forceRePaint = function() end
local q = app.queue

local wifi, connected = true, true
NetworkMgr.isWifiOn = function() return wifi end
NetworkMgr.isConnected = function() return connected end
local function online() wifi, connected = true, true end
local function offline() wifi, connected = false, false end
app.online = nil -- the app's own, not the harness's

local toasts, enabled = {}, {}
app.toast = function(_, text) toasts[#toasts + 1] = text end
app.message = function() end
Device.hasWifiToggle = function() return true end
NetworkMgr.enableWifi = function(_, cb) enabled[#enabled + 1] = cb; return true end
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
G_reader_settings:delSetting("wifi_enable_action")

local function job(id, status, extra)
    local j = { id = id, key = "k" .. id, source_id = "s", status = status,
        manga = { id = "m", title = "Manga" }, chapter = { id = "c" .. id, title = "Chapter " .. id } }
    for k, v in pairs(extra or {}) do j[k] = v end
    return j
end
local function icon(screen, name)
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and tostring(op.widget.file or ""):find("/" .. name .. ".svg", 1, true) then return op end
    end
end
local function reset(items)
    q.items = items
    q.worker, q.workers = nil, {}
    q.started, q.waiting_network, q.paused, q.storage_full = false, false, false, nil
    q.settings:saveSetting("download_paused", false)
    q.settings:delSetting("download_paused_reason")
    toasts, enabled = {}, {}
end
local function press(screen, name)
    local op = assert(icon(screen, name), "no " .. name .. " button")
    local hit = H.hitAt(screen, op.x + 2, op.y + 2)
    assert(hit, name .. " is not tappable")
    return hit.tap()
end

-- Button state ------------------------------------------------------------------
reset({ job("1", "queued"), job("2", "queued") })
online()
local screen = app:open("downloads")
check(q.started == true, "opened online with waiting entries: the queue starts by itself")
check(icon(screen, "play") and not icon(screen, "pause"), "nothing downloading yet: Play, not Pause")
app:pop()

reset({ job("1", "downloading"), job("2", "queued") })
q.worker = { item = q.items[1] }
q.workers = { q.worker }
screen = app:open("downloads")
check(icon(screen, "pause") and not icon(screen, "play"), "really downloading: Pause")
press(screen, "pause")
check(q:isPaused(), "Pause pauses the queue")
check(icon(app:top(), "play") and not icon(app:top(), "pause"), "paused: Play")
app:pop()

-- Waiting entries, not paused, nothing running (the reported case): one press of Play.
reset({ job("1", "queued") })
online()
screen = app:open("downloads")
q.started = false -- as when nothing moved after opening it
check(icon(screen, "play"), "waiting and idle: Play")
press(screen, "play")
check(q.started == true and not q:isPaused(), "one press of Play starts the queue")
app:pop()

-- Opening the queue --------------------------------------------------------------
-- Paused on purpose: stays paused across opens until Play.
reset({ job("1", "queued") })
q:pause()
online()
app:open("downloads"); app:pop()
app:open("downloads")
check(q:isPaused() and not q.started, "paused by the reader: opening does not start it, again and again")
check(icon(app:top(), "play"), "it offers Play")
press(app:top(), "play")
check(not q:isPaused() and q.started == true, "Play ends the pause and starts the queue")
app:pop()

-- Offline: opening starts nothing and never connects; Play does.
reset({ job("1", "queued") })
offline()
screen = app:open("downloads")
H.pump()
check(not q.started and #enabled == 0 and app.net == nil and #toasts == 0,
    "offline: opening neither starts the queue nor connects nor says anything")
check(icon(screen, "play"), "offline: Play")
press(screen, "play")
check(toasts[#toasts] == "Wi-Fi is off. Connecting…" and app.net ~= nil, "Play offline connects")
H.pump()
check(#enabled == 1, "in the background")
online(); enabled[1]()
check(q.started == true and toasts[#toasts] == "Wi-Fi connected", "and starts the queue once connected")
app:pop()

-- Nothing to run: opening and Play do not connect.
reset({ job("1", "done") })
offline()
app:open("downloads")
press(app:top(), "play")
H.pump()
check(#enabled == 0 and app.net == nil, "an empty queue never connects")
app:pop()

print("downloads_queue_ui: " .. H.count .. " checks passed")
os.exit(0)
