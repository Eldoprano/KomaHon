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
end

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
    if self.ui and self.ui.document then pcall(Reading.onPageUpdate, self.app, self.ui, page) end
end
function Manga:onCloseDocument()
    if self.ui and self.ui.document then pcall(Reading.onCloseDocument, self.app, self.ui) end
end

return Manga
