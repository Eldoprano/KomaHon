-- Download queue (Mihon's More → Download queue): progress per chapter,
-- pause/resume, reorder, cancel, retry, clear.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Downloads = Kit.Screen:extend{ name = "mangalibrary_downloads", swipe_back = true, keep_on_push = true }

-- Opening the queue starts waiting downloads when Wi-Fi is on and the reader
-- did not pause it (a pause stays until Play). Offline nothing happens: only
-- Play connects.
function Downloads:setup()
    self.page = 1
    self.app:autoStartQueue("queue opened")
end

local ACTIVE = { queued = true, downloading = true, building = true }

function Downloads:build()
    local app, m = self.app, self.m
    local queue = app.queue
    -- Rows a day after they ended leave the list (queue.lua pruneEnded).
    if queue:pruneEnded() > 0 then queue:_save() end
    local items = queue:list()
    local active, finished = {}, {}
    for _, job in ipairs(items) do
        -- Chapters opened to read online are a cache the reader did not queue.
        if job.temporary then
            -- not listed
        elseif ACTIVE[job.status] then active[#active + 1] = job else finished[#finished + 1] = job end
    end
    local paused = queue:isPaused()
    local running = app:queueRunning()
    local y = self:topBar{ title = "Download queue",
        subtitle = (#active > 0 and (#active .. " remaining" .. (app:pref("finish_downloads_before_sleep") and " · closing the cover waits" or ""))
            or "Nothing downloading") .. (paused and " · paused" or ""),
        back = function() app:pop() end,
        actions = {
            -- The true state: Pause only while something is downloading;
            -- otherwise Play, and one press starts the waiting chapters.
            { icon = running and "pause" or "play", cb = function()
                if running then queue:pause() else app:resumeDownloads() end
                self:refresh()
            end },
            { icon = "menu", cb = function() self:overflow() end },
        } }
    local rows = {}
    if #active > 0 then rows[#rows + 1] = { header = "In queue" } end
    for _, job in ipairs(active) do rows[#rows + 1] = { job = job } end
    if #finished > 0 then rows[#rows + 1] = { header = "Finished, failed and cancelled" } end
    for i = #finished, 1, -1 do rows[#rows + 1] = { job = finished[i] } end
    local pager_h = m.pager_h
    local bottom = m.h - pager_h
    local row_h, head_h = S(68), S(30)
    local pages, cur, used = {}, {}, 0
    for _, row in ipairs(rows) do
        local rh = row.header and head_h or row_h
        if used + rh > bottom - y and #cur > 0 then pages[#pages + 1] = cur; cur, used = {}, 0 end
        cur[#cur + 1] = row; used = used + rh
    end
    if #cur > 0 then pages[#pages + 1] = cur end
    self.total_pages = math.max(1, #pages)
    self.page = math.max(1, math.min(self.page, self.total_pages))
    if #rows == 0 then
        self:centerMessage("No downloads.\nQueue chapters from a manga's page.", y, bottom - y, { icon = "download" })
    end
    local ry = y
    for _, row in ipairs(pages[self.page] or {}) do
        if row.header then
            self:text(row.header, m.pad, ry + S(6), m.w - 2 * m.pad, { size = 13, bold = true, color = Kit.DARK })
            ry = ry + head_h
        else
            self:jobRow(row.job, ry, row_h)
            ry = ry + row_h
        end
    end
    self:pager(self.page, self.total_pages, bottom, function(p) self:goPage(p) end)
end

function Downloads:jobRow(job, y, h)
    local m = self.m
    local title = job.chapter and job.chapter.title or "Chapter"
    local x = m.pad
    local tw = m.w - 2 * m.pad - S(40)
    self:text(job.manga and job.manga.title or "Manga", x, y + S(6), tw, { size = 12, color = Kit.DARK })
    self:text(title, x, y + S(24), tw, { size = 15, bold = true })
    local status
    if job.status == "downloading" or job.status == "building" then
        local done, total = job.done or 0, job.total or 0
        status = (job.status == "building" and "Building " or "") .. (total > 0 and (done .. " / " .. total .. " pages") or "Starting…")
        -- Progress bar
        local bw = tw
        self:rect(x, y + h - S(12), bw, S(6), Kit.LIGHT)
        if total > 0 then self:rect(x, y + h - S(12), math.floor(bw * done / total), S(6), Kit.BLACK) end
    elseif job.status == "queued" then
        status = self.app:isOnline() and (job.message or "Waiting") or "Waiting for Wi-Fi"
    elseif job.status == "failed" then status = "Failed: " .. tostring(job.error or job.message or "")
    elseif job.status == "cancelled" then status = "Cancelled"
    else status = job.message or "Downloaded" end
    if job.status ~= "downloading" and job.status ~= "building" then
        self:text(status, x, y + S(46), tw, { size = 12, color = Kit.DARK })
    else
        self:text(status, m.w - m.pad - S(160), y + S(6), S(160), { size = 12, bold = true, align = "right" })
    end
    local icon = ({ queued = "queued", downloading = "download", building = "storage", failed = "error",
        cancelled = "close", done = "downloaded" })[job.status] or "download"
    self:icon(icon, m.w - m.pad - S(28), y + math.floor((h - S(28)) / 2) + S(6), S(28))
    self:rect(x, y + h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
    self:hit(0, y, m.w, h, function() self:jobMenu(job, title) end, function() self:jobMenu(job, title) end)
end

function Downloads:jobMenu(job, title)
    local app, queue = self.app, self.app.queue
    local items = {}
    if job.status == "queued" or job.status == "downloading" then
        items[#items + 1] = { text = "Move to top", callback = function() queue:prioritize(job.id); self:refresh() end }
        items[#items + 1] = { text = "Move to bottom", callback = function() queue:moveToEnd(job.id); self:refresh() end }
        items[#items + 1] = { text = "Cancel", callback = function() queue:cancel(job.id); self:refresh() end }
    elseif job.status == "failed" or job.status == "cancelled" then
        if job.error then items[#items + 1] = { text = tostring(job.error), enabled = false } end
        items[#items + 1] = { text = "Retry", callback = function() app:retryDownloads({ job.id }); self:refresh() end }
        items[#items + 1] = { text = "Remove from list", callback = function() queue:remove(job.id); self:refresh() end }
    elseif job.status == "done" then
        items[#items + 1] = { text = "Open manga", callback = function()
            local entry = app.library[job.source_id .. ":" .. tostring(job.manga.id)]
            if entry then app:open("manga", { entry = entry }) end
        end }
        items[#items + 1] = { text = "Remove from list (keeps file)", callback = function() queue:remove(job.id); self:refresh() end }
        if job.path then items[#items + 1] = { text = job.path, enabled = false } end
    end
    app:menu(title, items)
end

function Downloads:overflow()
    local app, queue = self.app, self.app.queue
    app:menu("Downloads", {
        { text = "Cancel all", callback = function()
            app:confirm("Cancel all queued downloads? Downloaded pages are kept for a retry.", "Cancel all", function()
                queue:cancelAll(); self:refresh()
            end)
        end },
        { text = "Retry all failed", callback = function()
            local ids = {}
            for _, job in ipairs(queue:list()) do
                if job.status == "failed" then ids[#ids + 1] = job.id end
            end
            app:retryDownloads(ids)
            self:refresh()
        end },
        { text = "Clear finished and cancelled", callback = function()
            local n = queue:clearFinished(); app:toast(n .. " removed"); self:refresh()
        end },
    })
end

function Downloads:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
end
function Downloads:onAppChanged(reason)
    if not Kit.quietChange(reason) then self:refresh() end
end

return Downloads
