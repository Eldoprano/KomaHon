-- "Finish downloads before sleeping" (pref finish_downloads_before_sleep).
--
-- Closing the sleep cover while chapters download would stop them: KOReader
-- turns Wi-Fi off and suspends. With the setting on, a cover close is held
-- back while the download queue has work and the device is online; the
-- device sleeps as soon as the queue is done, goes offline or pauses, or
-- after KeepAwake.MAX_SECONDS at most. Meanwhile Wi-Fi stays on and the
-- frontlight is off (Kobo).
--
-- Only the cover is held back. On a Kobo, KOReader gets the cover as its own
-- input event (UIManager.event_handlers.SleepCoverClosed / ...Opened,
-- frontend/device/kobo/device.lua), while the power button goes
-- PowerRelease → event_handlers.Suspend, and auto-suspend and the Sleep
-- gesture go UIManager:suspend() → event_handlers.Suspend. Only the cover
-- handlers are wrapped, so every other way to sleep still sleeps at once.
-- A power-button sleep during the wait ends the wait (KeepAwake.onSuspend).
--
-- If the cover is opened before the device slept, the reader is told why it
-- is still awake (once per wait).
local KeepAwake = {}
KeepAwake.MAX_SECONDS = 30 * 60
KeepAwake.CHECK_SECONDS = 5
KeepAwake.STAYED_AWAKE = "The Kobo stayed awake because chapters were downloading.\n\n" ..
    "You can change this in Settings → Downloads and storage → Finish downloads before sleeping."

-- Process-wide state (the plugin file is loaded again for every FileManager
-- and ReaderUI; the wrapped handlers must not be wrapped twice).
local S = package.loaded["mangalibrary.keepawake"] or {}
package.loaded["mangalibrary.keepawake"] = S
KeepAwake.state = S

local function deps()
    return S.UIManager or require("ui/uimanager"), S.Device or require("device")
end
local function now() return (S.clock or os.time)() end
local function log(...)
    local ok, logger = pcall(require, "logger")
    if ok then logger.info("mangalibrary: keep awake:", ...) end
end

-- Whether a cover close should wait now.
function KeepAwake.shouldDelay(app)
    if not app or app:pref("finish_downloads_before_sleep") == false then return false, "setting off" end
    local _, Device = deps()
    if Device.screen_saver_mode then return false, "already asleep" end
    if not app:isOnline() then return false, "offline" end
    if not app:queueBusy() then return false, "no downloads" end
    return true
end

local function light_off(Device)
    if not (Device.isKobo and Device:isKobo()) then return false end
    local powerd = Device.powerd or (Device.getPowerDevice and Device:getPowerDevice())
    if not powerd or not powerd.isFrontlightOn or not powerd:isFrontlightOn() then return false end
    pcall(powerd.turnOffFrontlight, powerd)
    return true
end
local function light_on(Device)
    local powerd = Device.powerd or (Device.getPowerDevice and Device:getPowerDevice())
    if powerd and powerd.turnOnFrontlight then pcall(powerd.turnOnFrontlight, powerd) end
end

function KeepAwake.waiting() return S.wait ~= nil end

local function stop_timer()
    local UIManager = deps()
    if S.check then UIManager:unschedule(S.check) end
end

-- Is the wait over? Then sleep the way the cover close would have.
function KeepAwake.check()
    local wait = S.wait
    if not wait then return end
    local UIManager = deps()
    local delay, why = KeepAwake.shouldDelay(S.app)
    if now() - wait.since >= KeepAwake.MAX_SECONDS then delay, why = false, "time limit" end
    if delay then
        UIManager:scheduleIn(KeepAwake.CHECK_SECONDS, S.check)
        return
    end
    S.wait = nil
    log("sleeping now (" .. tostring(why) .. ", waited " .. (now() - wait.since) .. " s)")
    wait.sleep()
end

-- The cover closed: sleep now, or wait for the downloads.
function KeepAwake.onCoverClosed(orig, ...)
    if S.wait then return end -- already waiting (a bouncing cover)
    local delay, why = KeepAwake.shouldDelay(S.app)
    if not delay then
        if why ~= "no downloads" and why ~= "setting off" then log("cover closed, not waiting:", why) end
        return orig(...)
    end
    local UIManager, Device = deps()
    local args = { ... }
    S.wait = { since = now(), sleep = function() return orig(unpack(args)) end }
    S.wait.light_off = light_off(Device)
    log("cover closed while downloading: sleeping when the downloads are done (at most "
        .. math.floor(KeepAwake.MAX_SECONDS / 60) .. " min)")
    S.check = S.check or function() KeepAwake.check() end
    stop_timer()
    UIManager:scheduleIn(KeepAwake.CHECK_SECONDS, S.check)
end

-- The cover opened before the device slept: it stayed awake, say why.
function KeepAwake.onCoverOpened(orig, ...)
    local wait = S.wait
    if wait then
        S.wait = nil
        stop_timer()
        local _, Device = deps()
        if wait.light_off then light_on(Device) end
        log("cover opened during the wait (" .. (now() - wait.since) .. " s)")
        if S.app and S.app.message then pcall(S.app.message, S.app, KeepAwake.STAYED_AWAKE) end
    end
    if orig then return orig(...) end
end

-- The device goes to sleep another way (power button, Sleep gesture,
-- auto-suspend): no more waiting.
function KeepAwake.onSuspend()
    if not S.wait then return end
    S.wait = nil
    stop_timer()
    log("slept another way during the wait")
end

-- Wrap KOReader's cover handlers (again if KOReader set new ones). Without
-- cover handlers (no cover, or "ignore sleep cover" set) nothing changes.
function KeepAwake.install(app)
    S.app = app
    local UIManager = deps()
    local h = UIManager.event_handlers
    if type(h) ~= "table" or not h.SleepCoverClosed then return false end
    if h.SleepCoverClosed ~= S.closed then
        local orig = h.SleepCoverClosed
        S.closed = function(...) return KeepAwake.onCoverClosed(orig, ...) end
        h.SleepCoverClosed = S.closed
    end
    if h.SleepCoverOpened and h.SleepCoverOpened ~= S.opened then
        local orig = h.SleepCoverOpened
        S.opened = function(...) return KeepAwake.onCoverOpened(orig, ...) end
        h.SleepCoverOpened = S.opened
    end
    return h.SleepCoverClosed == S.closed
end

return KeepAwake
