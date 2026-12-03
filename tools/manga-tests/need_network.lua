-- Asking for Wi-Fi (App:needNetwork) with Wi-Fi off. Run via run.py.
--  * Resume on the Download queue does not ask or block: it says "Wi-Fi is off.
--    Connecting…", queues the failed downloads again (not the cancelled ones)
--    and starts the queue once connected; Retry does the same for one entry;
--  * the entries read "Waiting for Wi-Fi" until then; every action connects
--    again (nothing is remembered);
--  * background work (auto start, auto update, auto sync, covers, tracker
--    updates, preloading) never asks;
--  * a downloaded chapter opens without any question.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "need-network")
local app, check = H.app, H.check
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
UIManager.forceRePaint = function() end
local q = app.queue

local wifi, connected = false, false
NetworkMgr.isWifiOn = function() return wifi end
NetworkMgr.isConnected = function() return connected end
local function online() wifi, connected = true, true end
local function offline() wifi, connected = false, false end

app.online = nil -- the app's own, not the harness's
check(type(app.needNetwork) == "function" and type(app.online) == "function", "App:needNetwork is there")

local confirms, enabled, toasts, said = {}, {}, {}, {}
app.confirm = function(_, text, ok_text, ok_cb, cancel_cb)
    confirms[#confirms + 1] = { text = text, button = ok_text, ok = ok_cb, cancel = cancel_cb }
end
app.toast = function(_, text) toasts[#toasts + 1] = text end
app.message = function(_, text) said[#said + 1] = text end
Device.hasWifiToggle = function() return true end
NetworkMgr.enableWifi = function(_, cb) enabled[#enabled + 1] = cb; return true end
NetworkMgr.runWhenConnected = function() error("must not be used on a Kobo") end
NetworkMgr.pending_connection, NetworkMgr.pending_connectivity_check = nil, nil
G_reader_settings:delSetting("wifi_enable_action")

local function job(id, status, extra)
    local j = { id = id, key = "k" .. id, source_id = "s", status = status,
        manga = { id = "m", title = "Manga" }, chapter = { id = "c" .. id, title = "Chapter " .. id } }
    for k, v in pairs(extra or {}) do j[k] = v end
    return j
end
local function items()
    q.items = {
        job("1", "failed", { error = "HTTPS connection or timeout failed" }),
        job("2", "cancelled"),
        job("3", "queued"),
        job("4", "failed", { error = "boom", preload = true }),
    }
    q.started, q.waiting_network = false, false
end
local function status(id)
    for _, j in ipairs(q.items) do if j.id == id then return j.status end end
end

-- Resume offline: no question, a toast, failed ones queued again, started after connecting.
items()
q:pause()
local screen = app:open("downloads")
offline()
local text = H.strings(app:top())
check(text:find("Waiting for Wi-Fi", 1, true), "offline: the queued entry reads Waiting for Wi-Fi")
app:resumeDownloads()
check(#confirms == 0 and #enabled == 0, "Resume offline returns at once, without a question")
check(toasts[#toasts] == "Wi-Fi is off. Connecting…", "it says it is connecting")
H.pump()
check(#enabled == 1, "Wi-Fi is turned on in the background")
check(not q:isPaused(), "the queue is resumed")
check(status("1") == "queued" and status("2") == "cancelled" and status("3") == "queued",
    "failed entries are queued again, cancelled ones are not")
check(status("4") == "failed", "failed preloads are not queued again")
check(not q.started, "nothing started before Wi-Fi is on")
online(); enabled[1]()
check(q.started == true, "once connected the queue starts")
check(toasts[#toasts] == "Wi-Fi connected", "it says it is connected")
app:pop()

-- Retry on one entry.
items()
offline()
confirms, enabled, toasts = {}, {}, {}
app:open("downloads")
check(app:retryDownloads({ "1" }) == 1 and #confirms == 0, "Retry offline asks nothing")
H.pump()
check(#enabled == 1, "Retry offline connects")
check(toasts[#toasts] == "Wi-Fi is off. Connecting…", "Retry says it is connecting")
check(status("1") == "queued", "the entry is queued again")
online(); enabled[1]()
check(q.started == true, "Retry goes on after connecting")
app:pop()

-- Every explicit action connects again: there is no remembered refusal (a second
-- press while connecting waits for the first attempt).
items()
offline()
confirms, enabled, toasts = {}, {}, {}
app:open("downloads")
app:resumeDownloads()
H.pump()
check(#enabled == 1 and not q.started, "Resume: Wi-Fi turned on, nothing started yet")
check(status("1") == "queued", "the failed entry is queued, not lost")
check(H.strings(app:top()):find("Waiting for Wi-Fi", 1, true), "entries read Waiting for Wi-Fi until connected")
q:pause(); app:resumeDownloads()
H.pump()
check(#confirms == 0 and #enabled == 1 and toasts[#toasts] == "Still connecting…",
    "pressing again while connecting starts no second connection")
app:netFail(app.net)
check(toasts[#toasts] == "Could not connect to Wi-Fi" and app.net == nil, "a failed attempt leaves nothing behind")
q:pause(); app:resumeDownloads(); H.pump()
check(#confirms == 0 and #enabled == 2, "afterwards the same screen connects again, never asks")
app:netFail(app.net)
app:pop()

-- Background work: silent offline.
offline()
confirms, enabled, toasts, said = {}, {}, {}, {}
items(); q.paused = false
check(app:autoStartQueue("test") == false, "auto start offline does nothing")
app:setPref("update_on_open", true)
app:setPref("last_library_update", 0)
app:autoUpdateLibrary()
app.settings:saveSetting("syncyomi", { url = "https://sync.example.org", api_key = "k" })
app.last_sync_attempt = nil
local sync_err
app:syncNow(function(err) sync_err = err end, { silent = true })
check(sync_err == "offline", "silent sync offline reports offline")
app.last_sync_attempt = nil
app:autoSync("open")
check(app.covers.online() == false, "covers see offline")
local entry = app:entry("mangadex", { id = "bg", title = "Background" }, true)
entry.chapters = { { id = "c1", number = 1 } }
entry.trackers = { anilist = { remote_id = 1, progress = 0 } }
app.settings:saveSetting("trackers", { anilist = { token = "t" } })
app.job = function() return {} end -- no real request from a test
pcall(app.updateTrackers, app, entry, 1)
pcall(app.preloadNext, app, entry, entry.chapters[1])
check(#confirms == 0 and #enabled == 0 and #toasts == 0 and #said == 0,
    "background work offline: no question, no toast, no message")

-- Reading a downloaded chapter: no question.
local path = H.tmp .. "/downloaded.cbz"
local f = assert(io.open(path, "wb")); f:write("PK"); f:close()
entry.downloads = { c1 = { path = path, title = "Chapter 1", number = 1 } }
pcall(app.openChapter, app, entry, entry.chapters[1])
check(#confirms == 0 and #enabled == 0, "a downloaded chapter opens offline without a question")

-- A chapter that is not downloaded does ask.
entry.downloads = {}
entry.chapters[2] = { id = "c2", number = 2 }
app.sources[entry.source] = app.sources[entry.source] or { id = entry.source, chapters = function() end, pages = function() end }
pcall(app.openChapter, app, entry, entry.chapters[2])
check(#confirms == 0, "an online chapter never asks")

print("need_network: " .. H.count .. " checks passed")
os.exit(0)
