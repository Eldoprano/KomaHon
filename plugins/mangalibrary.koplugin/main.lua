-- Manga Library: a Mihon/Tachiyomi-style manga app inside KOReader.
-- The plugin instance is thin; the shared App (app.lua) lives for the whole
-- KOReader process and survives switching between file browser and reader.
local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local App = dofile(HERE .. "app.lua")
local Reading = dofile(HERE .. "reading.lua")

local Manga = WidgetContainer:extend{ name = "mangalibrary", is_doc_only = false }

-- Process-wide: open the manga UI only on the first start, not every time
-- the file browser is re-created.
local boot = package.loaded["mangalibrary.boot"] or {}
package.loaded["mangalibrary.boot"] = boot

function Manga:onDispatcherRegisterActions()
    Dispatcher:registerAction("mangalibrary_open", { category = "none", event = "MangaLibraryOpen",
        title = "Manga Library", general = true })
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
    local is_reader = self.ui and self.ui.document ~= nil
    if is_reader then return end
    if Reading.restore(self.app) then return end
    local forced = os.getenv("MANGA_LIBRARY_START") == "1"
    if forced or (not boot.started and self.app:pref("start_in_manga")) then
        boot.started = true
        UIManager:nextTick(function() self.app:home() end)
    end
    boot.started = true
end

function Manga:addToMainMenu(items)
    local reader_items = self.ui and self.ui.document and Reading.menuItems(self.app, self.ui)
    if reader_items then
        table.insert(reader_items, 1, { text = "Open Manga Library", callback = function()
            Reading.backToManga(self.app, self.ui) end, separator = true })
        items.mangalibrary = { text = "Manga", sorting_hint = "navi", sub_item_table = reader_items }
        return
    end
    items.mangalibrary = { text = "Manga Library", sorting_hint = "search",
        callback = function() self.app:home() end }
end

function Manga:onMangaLibraryOpen()
    self.app:home()
    return true
end

function Manga:home() self.app:home() end

-- Reader events (only act on chapters opened from the manga UI).
function Manga:onReaderReady()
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
function Manga:onNetworkConnected()
    if self.app then
        if self.app.queue and self.app.queue.waiting_network then self.app.queue:start() end
        UIManager:scheduleIn(2, function() self.app:autoSync("network") end)
    end
end
function Manga:onResume()
    if self.app then UIManager:scheduleIn(5, function() self.app:autoSync("resume") end) end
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
