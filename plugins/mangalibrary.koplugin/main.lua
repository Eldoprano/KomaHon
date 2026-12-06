-- KomaHon: a Mihon/Tachiyomi-style manga app inside KOReader.
-- The plugin instance is thin; the shared App (app.lua) lives for the whole
-- KOReader process and survives switching between file browser and reader.
local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local App = dofile(HERE .. "app.lua")
local Reading = dofile(HERE .. "reading.lua")
local Sleep = dofile(HERE .. "sleepscreen.lua")
local KeepAwake = dofile(HERE .. "keepawake.lua")
local Memory = dofile(HERE .. "memory.lua")

local Manga = WidgetContainer:extend{ name = "mangalibrary", is_doc_only = false }

-- Process-wide: open the manga UI only on the first start, not every time
-- the file browser is re-created.
local boot = package.loaded["mangalibrary.boot"] or {}
package.loaded["mangalibrary.boot"] = boot

function Manga:onDispatcherRegisterActions()
    Dispatcher:registerAction("mangalibrary_open", { category = "none", event = "MangaLibraryOpen",
        title = "KomaHon", general = true })
    Dispatcher:registerAction("mangalibrary_next_chapter", { category = "none", event = "MangaNextChapter",
        title = "Manga: next chapter", reader = true })
    Dispatcher:registerAction("mangalibrary_prev_chapter", { category = "none", event = "MangaPrevChapter",
        title = "Manga: previous chapter", reader = true })
    Dispatcher:registerAction("mangalibrary_back", { category = "none", event = "MangaBackToManga",
        title = "Manga: back to manga page", reader = true })
end
function Manga:onMangaNextChapter() return Reading.gotoChapter(self.app, self.ui, 1) end
function Manga:onMangaPrevChapter() return Reading.gotoChapter(self.app, self.ui, -1) end
function Manga:onMangaBackToManga() return Reading.backToManga(self.app, self.ui) end

function Manga:init()
    self.app = App.get()
    self.app.ui = self.ui
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu and self.ui.menu.registerToMainMenu then
        self.ui.menu:registerToMainMenu(self)
    end
    -- Compatibility for older callers/tests.
    self.sources, self.queue, self.library = self.app.sources, self.app.queue, self.app.library
    self:moveSleepMessage()
    if self.app and self.app.settings then dofile(HERE .. "poweroff.lua").setDefault(self.app.settings) end
    Sleep.install(self.app)
    KeepAwake.install(self.app) -- again if KOReader set new cover handlers
    local is_reader = self.ui and self.ui.document ~= nil
    if is_reader then return end
    if Reading.restore(self.app) then return self:guardFileManager() end
    local forced = os.getenv("MANGA_LIBRARY_START") == "1"
    if forced or (not boot.started and self.app:pref("start_in_manga")) then
        boot.started = true
        self:guardFileManager()
        UIManager:nextTick(function() self.app:home() end)
    end
    boot.started = true
end

-- KOReader writes "Sleeping" (and "Powered off") in the middle of the screen,
-- over the page left on the e-ink display. Once, move it to the bottom edge
-- and give it a face. Only values still at KOReader's defaults change; its
-- sleep screen settings can change them again afterwards.
local SLEEP_MESSAGES = {
    screensaver_message = "Sleeping  (－ω－) zzZ",
    poweroff_screensaver_message = "Powered off  (｡•́︿•̀｡)",
    reboot_screensaver_message = "Rebooting  (・ω・)ノ",
}
function Manga:moveSleepMessage()
    local settings = self.app and self.app.settings
    if not settings or settings:isTrue("sleep_message_moved") then return end
    local key = "screensaver_message_vertical_position"
    local current = G_reader_settings:readSetting(key)
    if current == nil or current == 50 then G_reader_settings:saveSetting(key, 3) end
    local custom = G_reader_settings:readSetting("screensaver_message")
    if custom == nil or custom == "Sleeping" then
        for k, text in pairs(SLEEP_MESSAGES) do
            if G_reader_settings:hasNot(k) then G_reader_settings:saveSetting(k, text) end
        end
    end
    settings:saveSetting("sleep_message_moved", true)
end

-- The file browser comes up for a moment before the manga screens cover it
-- (start-up, leaving a chapter), and is never drawn (leaving a chapter: the
-- manga screens go up from its Show event, Reading.restore). Taps queued meanwhile
-- (a slow close, impatient tapping) would land on its undrawn title-bar
-- buttons, which crashes KOReader (IconButton: image.dimen is nil). Swallow
-- taps until a manga screen is up again.
function Manga:guardFileManager()
    local fm, app = self.ui, self.app
    if not fm or fm._mangalibrary_guarded then return end
    fm._mangalibrary_guarded = true
    app.fm_guard = true
    local handleEvent = fm.handleEvent
    fm.handleEvent = function(widget, event)
        -- App:_show lifts the guard shortly after a manga screen is up.
        if app.fm_guard and event and event.handler == "onGesture" then return true end
        local result = handleEvent(widget, event)
        -- Leaving a chapter: put the manga screens over the browser now,
        -- in the tick it is shown, so it is never painted (Reading.restore).
        if event and event.handler == "onShow" and app.restore_now then
            local ok, err = pcall(app.restore_now)
            if not ok then logger.warn("mangalibrary restore", err) end
        end
        return result
    end
    -- Never leave the browser dead if no manga screen comes up.
    UIManager:scheduleIn(5, function()
        if not app:top() then app.fm_guard = false end
    end)
end

function Manga:addToMainMenu(items)
    local reader_items = self.ui and self.ui.document and Reading.menuItems(self.app, self.ui)
    if reader_items then
        table.insert(reader_items, 1, { text = "Open KomaHon", callback = function()
            Reading.backToManga(self.app, self.ui) end, separator = true })
        items.mangalibrary = { text = "Manga", sorting_hint = "navi", sub_item_table = reader_items }
        return
    end
    items.mangalibrary = { text = "KomaHon", sorting_hint = "search",
        callback = function() self.app:home() end }
end

function Manga:onMangaLibraryOpen()
    self.app:home()
    return true
end

function Manga:home() self.app:home() end

-- Reader events (only act on chapters opened from the manga UI).
function Manga:onReaderReady()
    Memory.wakePeriodic()
    local ok, err = pcall(Reading.onReaderReady, self.app, self.ui)
    if not ok then logger.warn("mangalibrary onReaderReady", err) end
end
function Manga:onPageUpdate(page)
    if self.ui and self.ui.document then
        local ok, err = pcall(Reading.onPageUpdate, self.app, self.ui, page)
        if not ok then logger.warn("mangalibrary onPageUpdate", err) end
    end
end
-- SyncYomi: pick up progress made on other devices when Wi-Fi connects or
-- the device wakes (only when the manga UI is not in the middle of a chapter).
-- Unfinished downloads go on by themselves once online (App:autoStartQueue).
-- The plugin is loaded for the file browser and for the reader, and both can
-- hear an event: the app acts once per event.
local function once(app, name)
    local stamp = name .. ":" .. tostring(UIManager:getTime())
    if app.last_event == stamp then return false end
    app.last_event = stamp
    return true
end
function Manga:onNetworkConnected()
    local app = self.app
    if not app or not once(app, "connected") then return end
    local ok, err = pcall(app.onNetworkConnected, app)
    if not ok then logger.warn("mangalibrary onNetworkConnected", err) end
    UIManager:scheduleIn(2, function() app:autoSync("network") end)
end
function Manga:onNetworkDisconnecting()
    local app = self.app
    if app and once(app, "disconnecting") then pcall(app.onNetworkDisconnecting, app) end
end
function Manga:onSuspend()
    if self.app and once(self.app, "suspend") then KeepAwake.onSuspend() end
end
function Manga:onResume()
    local app = self.app
    if not app or not once(app, "resume") then return end
    local ok, err = pcall(app.onDeviceResume, app)
    if not ok then logger.warn("mangalibrary onResume", err) end
    UIManager:scheduleIn(5, function() app:autoSync("resume") end)
end

-- KOReader broadcasts FlushSettings before suspend, power off and exit.
function Manga:onFlushSettings()
    if self.app.dirty then
        local ok, err = pcall(self.app.flush, self.app)
        if not ok then logger.warn("mangalibrary flush", err) end
    end
end
function Manga:onCloseDocument()
    if self.ui and self.ui.document then
        local ok, err = pcall(Reading.onCloseDocument, self.app, self.ui)
        if not ok then logger.warn("mangalibrary onCloseDocument", err) end
    end
end

return Manga
