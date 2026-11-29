-- Bottom-tab re-tap shortcuts (Mihon) and back from "All chapters" without
-- rebuilding the manga page. Real KOReader widgets, SDL dummy display.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-nav-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp)
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local ffiutil = require("ffi/util")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
app.covers.start = function() end
app.queue._schedule = function() end
app.queue._save = function() end
app.queue.start = function() end

-- A manga with many chapters, the last 60 downloaded.
local now = os.time()
local chapters, read, downloads = {}, {}, {}
for c = 1, 400 do
    chapters[c] = { id = "c" .. c, number = c, title = "Chapter " .. c, date_upload = now - (400 - c) * 86400 }
    if c <= 300 then read["c" .. c] = true end
    if c > 340 then
        local p = tmp .. "/c" .. c .. ".cbz"
        local f = io.open(p, "w"); f:write("x"); f:close()
        downloads["c" .. c] = { path = p, title = "Chapter " .. c, number = c }
    end
end
local entry = app:entry("mangadex", { id = "big", title = "Big Manga",
    description = string.rep("A description that wraps over several lines. ", 30) }, true)
entry.chapters, entry.read, entry.downloads = chapters, read, downloads
app:setFavorite(entry, true)

-- Taps go through UIManager like real touches (top widget first).
local function tapAt(x, y)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 },
        time = require("ui/time").now() }))
end
local tabs = { library = 1, updates = 2, history = 3, browse = 4, more = 5 }
local function navTap(id)
    local m = app:top().m
    local tw = m.w / 5
    tapAt(math.floor((tabs[id] - 0.5) * tw), m.h - math.floor(m.nav_h / 2))
end
local function swallowing()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.name == "mangalibrary_swallow" then return w.widget end
    end
end
-- Let the swallower time out like on the device.
local function settle()
    if swallowing() then
        ffiutil.usleep(600000)
        UIManager:_checkTasks()
    end
    check(not swallowing(), "tap swallower closes by itself")
end

-- Re-tap shortcuts --------------------------------------------------------
local opened, searched = {}, {}
local open_chapter = app.openChapter
app.openChapter = function(_, e, c) opened[#opened + 1] = { entry = e, chapter = c } end
local input = app.input
app.input = function(_, title) searched[#searched + 1] = title end

app:showTab("library")
navTap("library")
check(#app.stack == 2 and app:top().name == "mangalibrary_options" and app:top().kind == "library_display",
    "re-tap Library opens the filter/sort sheet")
check(swallowing(), "taps right after a shortcut are swallowed")
navTap("library") -- the second tap of a double tap
check(#app.stack == 2 and app:top().kind == "library_display", "double tap opens the sheet once")
settle()

app:showTab("updates")
navTap("updates")
check(app:top().name == "mangalibrary_downloads", "re-tap Updates opens the download queue")
settle()

app:showTab("history")
navTap("history")
check(#opened == 0 and #app.stack == 1 and app:top().name == "mangalibrary_history",
    "re-tap History with no history does nothing")
settle()
entry.history = { chapter_id = "c301", time = now, page = 4 }
local older = app:entry("mangadex", { id = "old", title = "Older" }, true)
older.chapters = { { id = "o1", number = 1 } }
older.history = { chapter_id = "o1", time = now - 1000 }
app:showTab("history")
navTap("history")
check(#opened == 1 and opened[1].entry == entry and opened[1].chapter.id == "c301",
    "re-tap History resumes the most recently read chapter")
settle()
-- The last read chapter was finished: continue with the next one.
read.c301 = true
navTap("history")
check(#opened == 2 and opened[2].chapter.id == "c302", "re-tap History continues after a finished chapter")
settle()
read.c301 = nil

app:showTab("browse")
navTap("browse")
check(#searched == 1 and searched[1] == "Global search", "re-tap Browse opens the global search")
settle()

app:showTab("more")
navTap("more")
check(app:top().name == "mangalibrary_options" and app:top().kind == "settings", "re-tap More opens Settings")
settle()

-- A tap on another tab still switches; a quick second tap does not fire
-- that tab's shortcut.
app:showTab("library")
navTap("updates")
check(#app.stack == 1 and app:top().name == "mangalibrary_updates", "other tab switches tabs")
navTap("updates")
check(#app.stack == 1 and app:top().name == "mangalibrary_updates", "double tap on another tab only switches")
settle()
navTap("updates")
check(app:top().name == "mangalibrary_downloads", "a later tap on the active tab is the shortcut")
settle()
app:showTab("library")
navTap("history")
check(app:top().name == "mangalibrary_history" and #opened == 2, "switching to History does not resume")
settle()
app.openChapter, app.input = open_chapter, input

-- Back from "All chapters" ----------------------------------------------------
app:showTab("library")
app:open("manga", { entry = entry })
local s = app:top()
UIManager:forceRePaint()
local rebuilds, stats, dirty = 0, 0, 0
local rebuild = s.rebuild
s.rebuild = function(self) rebuilds = rebuilds + 1; return rebuild(self) end
local attributes = lfs.attributes
lfs.attributes = function(...) stats = stats + 1; return attributes(...) end
local setDirty = UIManager.setDirty
UIManager.setDirty = function(self, w, ...) if w == s then dirty = dirty + 1 end; return setDirty(self, w, ...) end
local function tapHit(pred)
    for i = #s.hits, 1, -1 do
        local h = s.hits[i]
        if h.tap and pred(h) then tapAt(h.x + 1, h.y + 1); return true end
    end
end
local function reset() rebuilds, stats, dirty = 0, 0, 0 end
local page_ops = s.ops
local row34 = require("device").screen:scaleBySize(34)
local function allChaptersHit(h) return h.h == row34 and h.x > s.m.w / 2 end
check(tapHit(allChaptersHit), "All chapters button found")
check(s.list_mode and s.page > 1, "All chapters opens at the page with the next chapter")
s:goPage(s.page - 1)
reset()
check(tapHit(function(h) return h.x == 0 and h.y == 0 end), "back arrow found")
check(not s.list_mode and s.page == 1, "back shows the manga page")
check(rebuilds == 0, "back does not rebuild the manga page (" .. rebuilds .. ")")
check(stats == 0, "back does not check files on disk (" .. stats .. ")")
check(dirty == 1, "back repaints once (" .. dirty .. ")")
check(s.ops == page_ops, "the kept page is shown")
UIManager:forceRePaint()
check(tapHit(allChaptersHit) and s.list_mode, "the kept page still takes taps")
s:showAllChapters(false)

-- Something changed while in the list: back rebuilds.
s:showAllChapters(true)
app:markRead(entry, { "c301" }, true)
reset()
s:showAllChapters(false)
check(rebuilds == 1 and not s.list_mode, "a change in the list rebuilds the page on back")
s:showAllChapters(true)
s:onAppChanged()
reset()
s:showAllChapters(false)
check(rebuilds == 1, "a download/queue change rebuilds the page on back")
-- Closing the screen frees the kept page.
s:showAllChapters(true)
check(s.kept_page, "page kept while in the list")
app:pop()
check(s.kept_page == nil, "closing the manga screen drops the kept page")
lfs.attributes, UIManager.setDirty = attributes, setDirty

app.queue:stop()
app:closeAll()
print("Navigation tests passed: " .. checks .. " checks")
os.exit(0)
