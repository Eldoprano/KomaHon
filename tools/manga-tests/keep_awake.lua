-- "Finish downloads before sleeping" (keepawake.lua): only a closed cover
-- waits, only while downloads run and the device is online, at most 30
-- minutes; the power button sleeps at once; opening the cover during the
-- wait says why the Kobo stayed awake. KOReader's cover and power events are
-- faked. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "keep-awake")
local check = H.check
local KeepAwake = dofile(root .. "/plugins/mangalibrary.koplugin/keepawake.lua")
local S = KeepAwake.state

-- Fake UIManager with the Kobo's power handlers, fake device and clock.
local tasks = {}
local UI = { event_handlers = {} }
function UI:scheduleIn(_, fn) tasks[#tasks + 1] = fn end
function UI:unschedule(fn)
    for i = #tasks, 1, -1 do if tasks[i] == fn then table.remove(tasks, i) end end
end
local function run_tasks()
    local list = tasks; tasks = {}
    for _, fn in ipairs(list) do fn() end
end
local light = true
local Device = { screen_saver_mode = false, is_cover_closed = false,
    isKobo = function() return true end,
    powerd = { isFrontlightOn = function() return light end,
        turnOffFrontlight = function() light = false end,
        turnOnFrontlight = function() light = true end } }
local clock = 1000
S.UIManager, S.Device, S.clock = UI, Device, function() return clock end
S.closed, S.opened, S.wait, S.check = nil, nil, nil, nil

-- What KOReader on a Kobo does (frontend/device/kobo/device.lua).
local slept = {}
local h = UI.event_handlers
h.Suspend = function() slept[#slept + 1] = "suspend"; Device.screen_saver_mode = true end
h.Resume = function() if Device.screen_saver_mode then Device.screen_saver_mode = false end end
h.PowerRelease = function() if Device.screen_saver_mode then h.Resume() else h.Suspend() end end
h.SleepCoverClosed = function() Device.is_cover_closed = true; h.Suspend() end
h.SleepCoverOpened = function() Device.is_cover_closed = false; h.Resume() end
local suspend_fn, power_fn = h.Suspend, h.PowerRelease

local app = { prefs = {}, online = true, busy = true, messages = {} }
function app:pref(k) if self.prefs[k] == nil then return true end return self.prefs[k] end
function app:isOnline() return self.online end
function app:queueBusy() return self.busy end
function app:message(text) self.messages[#self.messages + 1] = text end

check(KeepAwake.install(app) == true, "the cover handlers are wrapped")
check(h.Suspend == suspend_fn and h.PowerRelease == power_fn, "power button and suspend handlers stay KOReader's")
local wrapped = h.SleepCoverClosed
KeepAwake.install(app)
check(h.SleepCoverClosed == wrapped, "installing again does not wrap twice")

local function wake() -- back to an awake device with the cover open
    Device.screen_saver_mode, Device.is_cover_closed = false, false
    slept, tasks, S.wait = {}, {}, nil
    app.online, app.busy, app.prefs, app.messages = true, true, {}, {}
    light, clock = true, 1000
end

-- Cover closed while downloading online: it waits, then sleeps when done.
wake()
h.SleepCoverClosed()
check(#slept == 0 and KeepAwake.waiting(), "cover closed while downloading: not asleep yet")
check(light == false, "the frontlight is off while waiting")
clock = clock + 60; run_tasks()
check(#slept == 0 and KeepAwake.waiting() and #tasks == 1, "still downloading: still waiting, checked again")
app.busy = false; clock = clock + 5; run_tasks()
check(#slept == 1 and not KeepAwake.waiting(), "downloads done: the device sleeps")
check(Device.is_cover_closed == true, "slept the way the cover close does (KOReader's handler)")
check(#tasks == 0 and #app.messages == 0, "nothing left scheduled, nothing said")

-- The power button sleeps at once, also while downloading.
wake()
h.PowerRelease()
check(#slept == 1, "power button while downloading: asleep at once")

-- No internet: the cover sleeps at once.
wake(); app.online = false
h.SleepCoverClosed()
check(#slept == 1 and not KeepAwake.waiting(), "offline: cover close sleeps at once")

-- Nothing downloading / setting off: at once.
wake(); app.busy = false
h.SleepCoverClosed()
check(#slept == 1, "no downloads: cover close sleeps at once")
wake(); app.prefs.finish_downloads_before_sleep = false
h.SleepCoverClosed()
check(#slept == 1, "setting off: cover close sleeps at once")

-- Already asleep (cover closed on a sleeping device): KOReader's handling.
wake(); Device.screen_saver_mode = true
h.SleepCoverClosed()
check(#slept == 1 and not KeepAwake.waiting(), "already asleep: not held back")

-- The 30-minute limit.
wake()
h.SleepCoverClosed()
clock = clock + KeepAwake.MAX_SECONDS - 10; run_tasks()
check(#slept == 0, "29 minutes: still waiting")
clock = clock + 10; run_tasks()
check(#slept == 1 and not KeepAwake.waiting(), "30 minutes: asleep although still downloading")

-- Wi-Fi lost during the wait: sleep.
wake()
h.SleepCoverClosed()
app.online = false; run_tasks()
check(#slept == 1, "went offline while waiting: asleep")

-- Power button during the wait: asleep at once, the wait ends.
wake()
h.SleepCoverClosed()
h.PowerRelease(); KeepAwake.onSuspend()
check(#slept == 1 and not KeepAwake.waiting(), "power button during the wait: asleep at once")
app.busy = false; run_tasks()
check(#slept == 1, "no second suspend later")

-- Cover opened before the downloads were done: awake, told why, once.
wake()
h.SleepCoverClosed()
clock = clock + 120
h.SleepCoverOpened()
check(#slept == 0 and not KeepAwake.waiting(), "cover opened during the wait: awake, no more waiting")
check(#app.messages == 1 and app.messages[1] == KeepAwake.STAYED_AWAKE, "the reader is told why it stayed awake")
check(app.messages[1]:find("Settings → Downloads and storage → Finish downloads before sleeping", 1, true),
    "the message names the setting")
check(light == true and Device.is_cover_closed == false, "frontlight back on, cover open")
check(#tasks == 0, "no check left scheduled")
h.SleepCoverOpened()
check(#app.messages == 1, "told only once")
-- A cover opened without a wait says nothing.
wake(); h.SleepCoverOpened()
check(#app.messages == 0, "ordinary cover open: nothing said")

-- No cover handlers (KOReader set to ignore the sleep cover): nothing changes.
S.closed, S.opened = nil, nil
UI.event_handlers = { Suspend = suspend_fn }
check(KeepAwake.install(app) == false, "no cover handlers: nothing wrapped")
check(UI.event_handlers.SleepCoverClosed == nil and UI.event_handlers.SleepCoverOpened == nil,
    "no cover handlers added")

S.UIManager, S.Device, S.clock, S.closed, S.opened, S.wait = nil, nil, nil, nil, nil, nil

-- The app's side: what counts as downloads to wait for.
local real = H.app
local q = real.queue
q.items = {}
check(real:queueBusy() == false and real:queueStatus() == nil, "empty queue: not busy, no status line")
q.items[1] = { id = "p", status = "queued", preload = true }
check(real:queueBusy() == false and real:queueStatus() == nil, "only a preload: not busy, no status line")
q.items[2] = { id = "a", status = "downloading" }
q.items[3] = { id = "b", status = "queued" }
q.paused = false
check(real:queueBusy() == true, "chapters asked for: busy")
q.paused = true
check(real:queueBusy() == false, "paused: not busy")
q.paused = false

print("keep_awake: " .. H.count .. " checks passed")
os.exit(0)
