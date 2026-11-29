-- Live: browse MangaDex popular, open a manga, download first chapter, open reader.
local UIManager = require("ui/uimanager")
local app = PLUGIN.app
app.settings:saveSetting("download_dir", "/tmp/mangalibrary-shot/Manga")
local t0 = os.time()
local function log(s) print(string.format("[live %3ds] %s", os.time() - t0, s)); io.stdout:flush() end
local steps = {}
local function wait_until(cond, timeout, cb, label)
    local start = os.time()
    local function poll()
        local ok, v = pcall(cond)
        if ok and v then return cb() end
        if os.time() - start > timeout then log("TIMEOUT " .. label); shot("live_timeout_" .. label); UIManager:quit(); return end
        UIManager:scheduleIn(0.5, poll)
    end
    poll()
end
UIManager:nextTick(function()
    app:showTab("browse", { tab = 1 })
    shot("live_01_browse")
    app:open("source", { source = app.sources.mangadex, mode = "popular" })
    log("opened source")
    wait_until(function() local s = app:top(); return s.items and #s.items > 0 or s.error end, 60, function()
        local s = app:top()
        log("results " .. #s.items .. " err=" .. tostring(s.error))
        wait_until(function() return app.covers.worker == nil end, 60, function()
            s:refresh(); shot("live_02_popular")
            local idx = 1
            local function try_next()
            local item = s.items[idx]
            log("open manga " .. tostring(item and item.title))
            s:openManga(item)
            wait_until(function() local m = app:top(); return m.entry and m.entry.chapters and not m.loading or m.error end, 90, function()
                local m = app:top()
                log("chapters " .. #(m.entry.chapters or {}) .. " err=" .. tostring(m.error))
                if #(m.entry.chapters or {}) == 0 and idx < 8 then
                    idx = idx + 1; app:pop(); return try_next()
                end
                wait_until(function() return app.covers.worker == nil end, 30, function()
                    m:refresh(); shot("live_03_manga")
                    local asc = app.sortChapters(m.entry.chapters, false)
                    local ch = asc[1]
                    log("download " .. tostring(ch.title))
                    app:downloadChapters(m.entry, { ch })
                    app:open("downloads")
                    shot("live_04_queue")
                    wait_until(function() return app:isDownloaded(m.entry, ch.id) or (app:jobFor(m.entry, ch.id) or {}).status == "failed" end, 300, function()
                        local job = app:jobFor(m.entry, ch.id)
                        log("job status " .. tostring(job and job.status) .. " " .. tostring(job and (job.error or job.path)))
                        app:top():refresh(); shot("live_05_done")
                        app:pop()
                        app:top():refresh(); shot("live_06_manga_after")
                        if app:isDownloaded(m.entry, ch.id) then
                            app:openChapter(m.entry, ch)
                            wait_until(function() return require("apps/reader/readerui").instance ~= nil end, 30, function()
                                UIManager:scheduleIn(3, function()
                                    shot("live_07_reader")
                                    local ui = require("apps/reader/readerui").instance
                                    log("reader page " .. tostring(ui.paging and ui.paging.current_page) .. " history=" .. tostring(m.entry.history and m.entry.history.chapter_id))
                                    UIManager:quit()
                                end)
                            end, "reader")
                        else UIManager:quit() end
                    end, "download")
                end, "covers2")
            end, "chapters")
            end
            try_next()
        end, "covers")
    end, "results")
end)
UIManager:scheduleIn(600, function() log("global timeout"); UIManager:quit() end)
UIManager:run()
