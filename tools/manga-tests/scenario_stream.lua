-- Read online: open a chapter with 2 of 5 pages downloaded, turn onto a page
-- that is still missing, let it arrive, then finish the download and move
-- to the real CBZ. Run through shot.lua (see AGENTS.md).
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local lfs = require("libs/libkoreader-lfs")
local app = PLUGIN.app
local HERE = app.HERE
local Download = dofile(HERE .. "download.lua")
local Zip = dofile(HERE .. "zip.lua")
local Stream = dofile(HERE .. "stream.lua")
local root = "/tmp/mangalibrary-shot/Manga"
os.execute("mkdir -p '" .. root .. "'")
app.settings:saveSetting("download_dir", root)

local entry = app:entry("mangadex", { id = "st", title = "Stream Test" })
local chapter = { id = "s1", title = "Chapter 1", number = 1 }
entry.chapters = { chapter }
app:setFavorite(entry, true)
local final, _, working = Download.paths(root, "mangadex", entry.manga, chapter)
os.execute("mkdir -p '" .. working .. "'")
local function add_page(i)
    local bb = Blitbuffer.new(600, 900, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    bb:paintRect(50, 50 + i * 120, 500, 80, Blitbuffer.COLOR_BLACK)
    local path = working .. "/" .. string.format("%04d", i)
    bb:writePNG(path)
    bb:free()
    local f = assert(io.open(path .. ".ok", "w")); f:write("x\n"); f:close()
end
add_page(1); add_page(2)
local job = { id = "st1", status = "downloading", total = 5, done = 2, source_id = "mangadex",
    manga = entry.manga, chapter = chapter }

local checks = 0
local function check(c, m) if not c then print("FAIL " .. m); io.stdout:flush(); os.exit(1) end checks = checks + 1 end
local function later(t, fn) UIManager:scheduleIn(t, function()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then print("FAIL " .. err); io.stdout:flush(); os.exit(1) end
end) end
local ReaderUI = require("apps/reader/readerui")
UIManager:nextTick(function()
    app:showTab("library")
    app:open("manga", { entry = entry })
    check(Stream.ready(job), "two of five pages are enough to start")
    check(Stream.open(app, entry, chapter, job), "stream opened")
    local preview = app.reading.path
    later(2, function()
        local ui = ReaderUI.instance
        check(ui and ui.document.file == preview, "reader shows the preview")
        check(ui.document:getPageCount() == 5, "preview has all five pages")
        check(app.reading.stream.built == 2, "two real pages in the preview")
        ui:handleEvent(Event:new("GotoPage", 3))
        later(1, function()
            check(app.reading.stream.waiting == 3, "waiting for page 3")
            shot("stream_01_placeholder")
            add_page(3); add_page(4); add_page(5)
            job.done = 5
            app:onQueueChange({ job })
            later(2.5, function()
                local ui2 = ReaderUI.instance
                check(ui2.document.file == preview, "still the preview")
                check(app.reading and app.reading.stream and app.reading.stream.built == 5, "preview rebuilt with five pages")
                check(ui2.paging.current_page == 3, "reopened at page 3: " .. tostring(ui2.paging.current_page))
                check(app.reading.path == preview, "still reading the same chapter")
                shot("stream_02_arrived")
                -- The download finishes: the real CBZ takes over at the next page turn.
                local entries = {}
                for i = 1, 5 do
                    entries[i] = { path = working .. "/" .. string.format("%04d", i), name = string.format("%04d.png", i) }
                end
                os.execute("mkdir -p '" .. final:match("(.*)/") .. "'")
                Zip.write(final, entries)
                job.status, job.path = "done", final
                app:onQueueChange({ job })
                check(ReaderUI.instance.document.file == preview, "no reload while reading a real page")
                later(1, function()
                    ReaderUI.instance:handleEvent(Event:new("GotoPage", 4))
                    later(3, function()
                        local ui3 = ReaderUI.instance
                        check(ui3.document.file == final, "moved to the finished CBZ")
                        check(ui3.paging.current_page == 4, "at page 4: " .. tostring(ui3.paging.current_page))
                        check(app.reading and app.reading.stream == nil and app.reading.path == final, "stream done")
                        check(lfs.attributes(preview, "mode") == nil, "preview removed")
                        print("stream scenario: " .. checks .. " checks passed"); io.stdout:flush()
                        UIManager:quit()
                    end)
                end)
            end)
        end)
    end)
end)
UIManager:run()
