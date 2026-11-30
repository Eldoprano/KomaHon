-- Opening and leaving a chapter with the real ReaderUI, FileManager and
-- PageBrowserWidget (SDL dummy display). Run via run.py.
--  * the "Opening Chapter N…" card (ui/progresspopup.lua, reading.lua):
--    the read-online wait card is handed over, not closed, when the app
--    opens the reader; taps are swallowed; it closes once the reader is
--    ready; a missing file or a timeout closes it with a message and keeps
--    or brings back the manga page;
--  * leaving the reader: the manga screen goes up in the tick the file
--    browser is shown, so the file browser is never painted (one paint pass);
--    the file browser tap guard is still there;
--  * page browser: no bottom ribbon, grid page-aligned (first cell = page 1
--    of the grid page holding the current page), bottom taps are thumbnails.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local TMP = "/tmp/mangalibrary-reader-flow-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/books")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Screen = Device.screen
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
local HERE = app.HERE
app.covers.start = function() end
app.queue._schedule = function() end
app.queue._save = function() end
app.queue.start = function() end
local messages = {}
app.message = function(_, text) messages[#messages + 1] = tostring(text) end
local Reading = dofile(HERE .. "reading.lua")
local Zip = dofile(HERE .. "zip.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local function later(t, fn)
    UIManager:scheduleIn(t, function()
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then print("FAIL: " .. err); io.stdout:flush(); os.exit(1) end
    end)
end
local function shown(widget)
    for _, w in ipairs(UIManager._window_stack) do if w.widget == widget then return true end end
    return false
end
local function gesture(widget, kind, x, y, direction)
    return widget:handleEvent(Event:new("Gesture", { ges = kind, direction = direction,
        pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = require("ui/time").now() }))
end

-- A 30-page chapter on disk.
local PAGES = 30
local function make_cbz(path)
    local entries = {}
    for i = 1, PAGES do
        local bb = Blitbuffer.new(300, 450, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        bb:paintRect(20, 20 + (i % 10) * 40, 260, 30, Blitbuffer.COLOR_BLACK)
        local p = TMP .. string.format("/p%02d.png", i)
        bb:writePNG(p)
        bb:free()
        entries[i] = { path = p, name = string.format("%04d.png", i) }
    end
    Zip.write(path, entries)
end
-- A manga of a source that no longer exists: its downloads still open.
local entry = app:entry("mangadex", { id = "flow", title = "Flow Manga" }, true)
local ch1 = { id = "c1", number = 1, title = "Chapter 1" }
local ch2 = { id = "c2", number = 2, title = "Chapter 2" }
entry.chapters = { ch1, ch2 }
entry.downloads = { c1 = { path = TMP .. "/books/c1.cbz", title = "Chapter 1", number = 1 },
    c2 = { path = TMP .. "/books/c2.cbz", title = "Chapter 2", number = 2 } }
make_cbz(entry.downloads.c1.path)
make_cbz(entry.downloads.c2.path)
app:setFavorite(entry, true)
assert(app:sourceGone(entry), "the test manga belongs to a removed source")

-- ------------------------------------------------- popup unit behaviour
local Popup = dofile(HERE .. "ui/progresspopup.lua")
local p = Popup.show{ title = "Downloading Chapter 9", detail = "Starting…" }
check(p.title == "Opening Chapter 9…", "read-online card says Opening, not Downloading: " .. tostring(p.title))
p:update("Opening…", 1)
p:dismiss() -- what app.lua does right before opening the reader
check(shown(p) and p.locked and p.handoff, "a dismiss by the app only hands the card off")
gesture(p, "tap", 10, 10)
check(shown(p) and not p.closed_popup, "taps during the hand-off are swallowed")
check(Reading.showOpening(app, ch1) == p and app.opening_popup == p, "Reading.open takes the card over")
Reading.openDone(app)
check(p.closed_popup and not shown(p) and app.opening_popup == nil, "reader ready: card closed")
local q = Popup.show{ title = "Downloading Chapter 3" }
q:dismiss()
local tapped = Popup.show{ title = "Downloading Chapter 4" }
gesture(tapped, "tap", 10, 10)
check(tapped.closed_popup, "a tap while waiting still means not now")
-- Timeout: card closed, message, manga screens back.
Popup.OPEN_TIMEOUT = 0.2
local t = Popup.show{ title = "x" }
local timed_out = false
t:opening(app, function(popup) timed_out = true; popup:dismiss(false) end)
gesture(t, "tap", 10, 10)
check(shown(t) and not t.closed_popup, "locked card ignores taps")

later(0.5, function()
    check(q.closed_popup and not shown(q), "a card nobody takes over closes by itself")
    check(timed_out and t.closed_popup, "timeout handler ran")

    -- ---------------------------------------- start: file browser + manga page
    local FileManager = require("apps/filemanager/filemanager")
    local fm_init = FileManager.init
    local fm_instances = {}
    FileManager.init = function(fm, ...)
        fm_init(fm, ...)
        -- KomaHon is a FileManager plugin on the device, loaded in init (the
        -- test runtime may already load it from its plugins folder).
        if not fm.mangalibrary then fm:registerModule("mangalibrary", Manga:new{ ui = fm }, true) end
        fm_instances[#fm_instances + 1] = fm
    end
    local fm_paints = 0
    local fm_paint = FileManager.paintTo
    FileManager.paintTo = function(...) fm_paints = fm_paints + 1; return fm_paint(...) end
    FileManager:showFiles(TMP .. "/books")
    app:showTab("library")
    app:open("manga", { entry = entry })
    local manga_screen = app:top()
    check(manga_screen.name == "mangalibrary_manga", "manga page open")

    -- Missing file: message, manga page stays, no card left.
    messages = {}
    check(Reading.open(app, entry, { id = "zz", title = "Gone" }, { path = TMP .. "/nope.cbz" }) == false,
        "missing file is not opened")
    check(app:top() == manga_screen and app.opening_popup == nil and messages[1]
        and messages[1]:find("missing", 1, true), "missing file: message, still on the manga page")

    -- ------------------------------ read-online card -> reader (app.lua path)
    local wait = Popup.show{ title = "Downloading " .. ch1.title, detail = "Loading…" }
    app.pending_open = { key = app:entryKey(entry), chapter_id = "c1", dialog = wait }
    -- Look at the card at the moment the reader starts opening.
    local ReaderUI = require("apps/reader/readerui")
    local showReader = ReaderUI.showReader
    local at_open
    ReaderUI.showReader = function(...)
        at_open = { popup = app.opening_popup, shown = shown(wait), locked = wait.locked, stack = #app.stack }
        ReaderUI.showReader = showReader
        return showReader(...)
    end
    app:onQueueChange({}) -- chapter c1 is on disk: app.lua opens it on the next tick
    check(shown(wait) and wait.locked, "app.lua's dismiss keeps the card up")
    later(2.5, function()
        check(at_open and at_open.popup == wait and at_open.shown and at_open.locked and at_open.stack == 0,
            "the same card stays up, locked, while the reader opens")
        check(not tostring(wait.title):find("ownload"), "no 'download' in the card title")
        local ui = ReaderUI.instance
        check(ui and ui.document and ui.document.file == entry.downloads.c1.path, "reader opened chapter 1")
        check(wait.closed_popup and not shown(wait) and app.opening_popup == nil, "card closed once the reader is up")

        -- ------------------------------------------------ page browser
        ui:handleEvent(Event:new("GotoPage", 14))
        Reading.showPages(app, ui)
        local b = app.reading.page_browser
        check(b ~= nil, "page browser shown")
        check(b.nb_grid_items == 12 and b.grid[1].page_idx == 13 and b.grid[12].page_idx == 24,
            "grid page-aligned: 13..24 for page 14, got " .. tostring(b.grid[1].page_idx))
        local group = b[1][1]
        local has_row = false
        for _, w in ipairs(group) do if w == b.row then has_row = true end end
        check(not has_row, "no ribbon in the layout")
        check(b.grid_height == Screen:getHeight() - b.title_bar_h, "grid uses the ribbon's height")
        check(b[1].height == Screen:getHeight() and b.dimen.h == Screen:getHeight(), "widget fits the screen")
        later(1.5, function()
            UIManager:forceRePaint()
            Screen.bb:writePNG(TMP .. "/pages_grid.png")
            -- A tap at the bottom edge is a thumbnail tap (or nothing), never the ribbon.
            local before = b.focus_page
            gesture(b, "swipe", Screen:getWidth() / 2, Screen:getHeight() - 5, "west")
            check(b.grid[1].page_idx == 25 and b.focus_page == before + 12, "swipe at the bottom: next grid page")
            gesture(b, "swipe", Screen:getWidth() / 2, Screen:getHeight() / 2, "east")
            check(b.grid[1].page_idx == 13, "swipe back: 13 again")
            b:onClose()
            check(app.reading.page_browser == nil, "page browser closed")
            -- Opened on page 3: page 1 top-left.
            ui:handleEvent(Event:new("GotoPage", 3))
            local b2 = Reading.PageBrowser():new{ ui = ui }
            check(b2.grid[1].page_idx == 1 and b2.grid[3].page_idx == 3, "page 3: grid starts at page 1 top-left")
            b2:free()

            -- ---------------------------- leave the reader: no file browser frame
            local passes, painted_manga = 0, 0
            local afterPaint = Screen.afterPaint
            Screen.afterPaint = function(...) passes = passes + 1; return afterPaint(...) end
            local ms_paint = manga_screen.paintTo
            manga_screen.paintTo = function(...) painted_manga = painted_manga + 1; return ms_paint(...) end
            fm_paints = 0
            local n_fm = #fm_instances
            -- The manga screen must be over the file browser when show()
            -- returns, before any repaint (on a Kobo the next tick comes
            -- after a paint; on a fast PC it may not, so check it here).
            local uishow = UIManager.show
            local over_fm
            UIManager.show = function(um, widget, ...)
                local r = uishow(um, widget, ...)
                if getmetatable(widget) and widget.file_chooser ~= nil and over_fm == nil then
                    local fm_i, ms_i
                    for i, w in ipairs(um._window_stack) do
                        if w.widget == widget then fm_i = i elseif w.widget == manga_screen then ms_i = i end
                    end
                    over_fm = fm_i ~= nil and ms_i ~= nil and ms_i > fm_i
                end
                return r
            end
            -- Like the reader menu's Back: from a scheduled callback.
            UIManager:forceRePaint() -- the reader's own pending repaint
            UIManager:nextTick(function() passes = 0; Reading.backToManga(app, ui) end)
            later(1, function()
                Screen.afterPaint = afterPaint
                UIManager.show = uishow
                check(over_fm == true, "manga screen is over the file browser as soon as it is shown")
                check(#fm_instances == n_fm + 1, "a new file browser came up under KomaHon")
                check(fm_paints == 0, "file browser never painted (" .. fm_paints .. " paints)")
                check(app:top() == manga_screen and shown(manga_screen) and painted_manga > 0, "back on the manga page")
                check(passes == 1, "one paint pass from reader to manga page, got " .. passes)
                local fm = fm_instances[#fm_instances]
                check(fm._mangalibrary_guarded, "file browser tap guard installed")
                check(app.restore_now == nil, "restore ran once")

                -- --------------------------- downloaded chapter: fresh card
                app:openChapter(entry, ch2)
                local card = app.opening_popup
                check(card and shown(card) and card.title == "Opening Chapter 2…", "downloaded chapter: Opening card")
                gesture(card, "tap", 10, 10)
                check(not card.closed_popup and app.reading and app.reading.chapter_id == "c2",
                    "tap on the card while opening does nothing")
                later(2.5, function()
                    local ui2 = require("apps/reader/readerui").instance
                    check(ui2 and ui2.document.file == entry.downloads.c2.path, "chapter 2 open")
                    check(card.closed_popup and not shown(card), "card closed when the reader is ready")
                    ui2:onClose()
                    FileManager.init, FileManager.paintTo = fm_init, fm_paint
                    print("reader flow: " .. checks .. " checks passed (grid shot " .. TMP .. "/pages_grid.png)")
                    io.stdout:flush()
                    os.exit(0)
                end)
            end)
        end)
    end)
end)
UIManager:scheduleIn(30, function() print("FAIL: timed out"); io.stdout:flush(); os.exit(1) end)
UIManager:run()
