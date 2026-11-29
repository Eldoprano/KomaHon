-- Reader loop: open chapter 1, hit end, read next (chapter 2), back to manga page.
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local app = PLUGIN.app
local dir = "/tmp/mangalibrary-shot/Manga/Test"
os.execute("mkdir -p '" .. dir .. "'")
local function cbz(name, pages)
    local tmp = "/tmp/mangalibrary-shot/pages_" .. name:gsub("%s", "_")
    os.execute("mkdir -p " .. tmp)
    for p = 1, pages do
        local bb = Blitbuffer.new(600, 900, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        bb:paintRect(50, 50 + p * 60, 500, 80, Blitbuffer.COLOR_BLACK)
        bb:writePNG(string.format("%s/%03d.png", tmp, p))
    end
    local path = dir .. "/" .. name .. ".cbz"
    os.execute("cd " .. tmp .. " && zip -q -0 '" .. path .. "' *.png")
    return path
end
local entry = app:entry("mangadex", { id = "rt", title = "Reader Test" })
entry.chapters = { { id = "c1", title = "Chapter 1", number = 1 }, { id = "c2", title = "Chapter 2", number = 2 } }
entry.downloads = { c1 = { path = cbz("Chapter 1", 3) }, c2 = { path = cbz("Chapter 2", 2) } }
app:setFavorite(entry, true)
local checks = 0
local function check(c, m) if not c then print("FAIL " .. m); io.stdout:flush(); os.exit(1) end checks = checks + 1 end
local function later(t, fn) UIManager:scheduleIn(t, function()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then print("FAIL " .. err); io.stdout:flush(); os.exit(1) end
end) end
UIManager:nextTick(function()
    app:showTab("library")
    app:open("manga", { entry = entry })
    app:openChapter(entry, entry.chapters[1])
    later(2, function()
        local ReaderUI = require("apps/reader/readerui")
        local ui = ReaderUI.instance
        check(ui and ui.document.file == entry.downloads.c1.path, "reader opened chapter 1")
        if false then print("DBG plugin in reader: " .. tostring(ui.mangalibrary) .. " reading=" .. tostring(app.reading and app.reading.path) .. " hooked=" .. tostring(ui._mangalibrary_hooked)); io.stdout:flush() end
        check(#app.stack == 0 and app.return_stack, "manga screens hidden while reading")
        ui:handleEvent(Event:new("GotoPage", 3))
        later(1, function()
            check(entry.read.c1 == true, "last page marks chapter read")
            shot("reader_01_lastpage")
            ui:handleEvent(Event:new("EndOfBook"))
            later(1, function()
                local top = UIManager:getTopmostVisibleWidget()
                check(top and top.name == "mangalibrary_transition", "chapter transition page shown")
                shot("reader_02_transition")
                local Reading = dofile(PLUGIN.app.HERE .. "reading.lua")
                -- Tap in the middle of the page: continue to the next chapter.
                top:onTap(nil, { pos = { x = math.floor(top.m.w / 2), y = math.floor(top.m.h / 2) } })
                later(2, function()
                    local ui2 = ReaderUI.instance
                    check(ui2 and ui2.document.file == entry.downloads.c2.path, "next chapter opened")
                    check(app.reading.chapter_id == "c2" and entry.history.chapter_id == "c2", "history follows")
                    shot("reader_03_next")
                    check(require("device").input.disable_double_tap == false, "double-tap zoom enabled in the reader")
                    -- Double tap zooms; dragging then follows the finger.
                    ui2.zooming:onToggleFreeZoom(nil, { pos = { x = 300, y = 400 } })
                    check(ui2.view.zoom_mode == "free", "double tap zooms in")
                    local before = ui2.view.visible_area:copy()
                    ui2:onGesture({ ges = "pan", pos = require("ui/geometry"):new{ x = 400, y = 500, w = 0, h = 0 }, relative = { x = -60, y = -80 },
                        direction = "northwest", distance = 100, time = require("ui/time").now() })
                    check(ui2.view.visible_area ~= before, "drag moves the zoomed page while the finger is down")
                    ui2:onGesture({ ges = "pan_release", pos = require("ui/geometry"):new{ x = 340, y = 420, w = 0, h = 0 }, time = require("ui/time").now() })
                    ui2.zooming:onToggleFreeZoom(nil, { pos = { x = 300, y = 400 } })
                    check(ui2.view.zoom_mode ~= "free", "double tap again zooms out")
                    -- Centre tap: the compact manga menu, not KOReader's menus.
                    Reading.showMenu(app, ui2)
                    local menu = UIManager:getTopmostVisibleWidget()
                    check(menu and menu.name == "mangalibrary_readermenu", "compact reader menu shown")
                    UIManager:forceRePaint()
                    shot("reader_05_menu")
                    -- Top-left back arrow goes back to the manga page.
                    menu:onTap(nil, { pos = { x = menu.m.pad + 5, y = 20 } })
                    later(2, function()
                        local top2 = app:top()
                        check(top2 and top2.name == "mangalibrary_manga", "returned to manga page: " .. tostring(top2 and top2.name))
                        shot("reader_04_back")
                        print("Reader loop passed: " .. checks .. " checks"); io.stdout:flush()
                        UIManager:quit()
                    end)
                end)
            end)
        end)
    end)
end)
UIManager:scheduleIn(60, function() print("FAIL timeout"); UIManager:quit() end)
UIManager:run()
