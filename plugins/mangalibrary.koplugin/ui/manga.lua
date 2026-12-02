-- Manga details (Mihon's MangaScreen): cover + info header, library/tracking
-- buttons, description, chapter list with read/bookmark/download state,
-- Start/Resume button, chapter selection mode.
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local MangaScreen = Kit.Screen:extend{ name = "mangalibrary_manga", swipe_back = false, keep_on_push = true }

local STATUS = { ongoing = "Ongoing", completed = "Completed", hiatus = "On hiatus",
    cancelled = "Cancelled", publishing_finished = "Publishing finished", unknown = "Unknown" }

function MangaScreen:setup()
    self.page = 1
    self.selected = {}
    self.key = self.app:entryKey(self.entry)
end

-- The manga moved to another source ("Install source" of a source KomaHon once
-- had built in): show its new entry.
function MangaScreen:follow(moved)
    local app = self.app
    local key = moved and app:entryKey(moved) or app.moved_entries[self.key]
    local entry = key and app.library[key]
    if not entry or entry == self.entry then return false end
    self.entry, self.key = entry, key
    self.selected, self.page, self.positioned, self.anchor = {}, 1, nil, nil
    self.kept_gen = nil
    self:dropPage()
    return true
end

function MangaScreen:onShown()
    self:follow()
    local entry = self.app.library[self.key] or self.entry
    self.entry = entry
    -- A missing source: whether the server has it needs its whole extension
    -- list. Read it now when online and not known yet (never asks for Wi-Fi).
    local ext = self.app.extensions
    if self.app:sourceMissing(entry) and ext and not self.list_asked and not ext:hasFullList() then
        self.list_asked = true
        ext:ensureList(function(_, loaded)
            if loaded and not self.closed then self.kept_gen = nil; self:refresh() end
        end)
    end
    local stale = not entry.favorite and os.time() - (entry.last_update or 0) > 3600
    -- Offline: show what is stored; only ask for Wi-Fi when there is nothing
    -- to show at all (a manga opened from Browse without a chapter list).
    local nothing = entry.chapters == nil and not (entry.downloads and next(entry.downloads))
    -- A source that is gone has nothing to fetch (see the Migrate banner).
    if not self.loading and not self.app:sourceGone(entry)
        and ((entry.chapters == nil or stale) and self.app:isOnline() or nothing) then
        self:fetch()
    end
    local cover = self.app:coverItem(entry)
    self.cover_item = cover
    self.app.covers:start({ cover })
end

function MangaScreen:migrate()
    self.app:open("migrate", { entry = self.entry })
end

-- "Install source": install the server's extension for the missing source
-- (its extension list is read first when needed); the manga works again
-- right here.
function MangaScreen:getSource()
    local app = self.app
    if app:isOnline() then
        self.status = "Installing the source…"
        self:refresh()
    end
    local function done() self.status = nil end
    app:offerGetSource(self.entry, function(moved)
        done()
        if self.closed then return end
        local switched = self:follow(moved)
        self.kept_gen = nil
        self:refresh()
        if not switched then self:fetch() end
    end, function()
        done()
        if not self.closed then self:refresh(); self:migrate() end
    end, function()
        done()
        if not self.closed then self:refresh() end
    end)
end

function MangaScreen:fetch()
    local app = self.app
    if app:sourceGone(self.entry) then
        return app:goneNotice(self.entry, function() if not self.closed then self:fetch() end end,
            function() if not self.closed then self:migrate() end end)
    end
    self.loading, self.error = true, nil
    self:refresh()
    app:online(function()
        self.job = app:refreshManga(self.entry, function(err, entry)
            self.loading, self.job = false, nil
            if err then self.error = err else self.entry = entry end
            -- Finished while another screen is on top: the kept page still
            -- says "loading".
            self.kept_gen = nil
            if not self.closed then
                self:refresh()
                local cover = app:coverItem(self.entry)
                if app.covers:wants(cover) then app.covers:start({ cover }) end
            end
        end)
    end)
end

function MangaScreen:onCloseWidget()
    if self.job and not self.hidden_by_push then self.job:cancel(); self.job = nil; self.loading = false end
    self:dropPage()
    Kit.Screen.onCloseWidget(self)
end

-- Any rebuild other than turning pages in "All chapters" may change what the
-- manga page shows (read marks, downloads, sort, covers): forget the kept page.
function MangaScreen:rebuild()
    if self.kept_page and not self.paging then self:dropPage() end
    Kit.Screen.rebuild(self)
end

function MangaScreen:onCoversUpdated() self:refresh() end
function MangaScreen:onAppChanged(reason)
    if not Kit.quietChange(reason) then self:refresh() end
end

function MangaScreen:chapters()
    local app, entry = self.app, self.entry
    local source = entry.chapters
    if not source and entry.downloads and next(entry.downloads) then
        -- Never fetched (offline, or an older library): list what is on disk.
        source = {}
        for id, record in pairs(entry.downloads) do
            source[#source + 1] = { id = id, number = tonumber(record.number),
                title = record.title or (record.path or ""):match("([^/]+)%.%w+$") or tostring(id) }
        end
    end
    local list = app:visibleChapters(entry, app.sortChapters(source or {}, app:pref("chapter_sort_desc")))
    local filter = app:pref("chapter_filter") or {}
    if not next(filter) then return list end
    local out = {}
    for _, c in ipairs(list) do
        local id = tostring(c.id)
        -- true: only chapters that have it; false: only those that do not.
        local function test(key, has)
            local want = filter[key]
            if want == nil then return true end
            return (want == true) == (has and true or false)
        end
        local ok = test("unread", not (entry.read and entry.read[id]))
            and test("downloaded", app:isKept(entry, id))
            and test("bookmarked", entry.bookmarks and entry.bookmarks[id])
        if ok then out[#out + 1] = c end
    end
    return out
end

local function fmt_date(t)
    t = tonumber(t)
    if not t or t <= 0 then return nil end
    if t > 1e11 then t = t / 1000 end
    return os.date("%d/%m/%y", t)
end

function MangaScreen:build()
    self:follow()
    local app, m, entry = self.app, self.m, self.entry
    local nsel = 0
    for _ in pairs(self.selected) do nsel = nsel + 1 end
    local y
    if nsel > 0 then
        y = self:topBar{ title = nsel .. " selected", selection = true, close_icon = true,
            back = function() self.selected = {}; self:refresh() end,
            actions = {
                { icon = "bookmark", cb = function() self:bookmarkSelected() end },
                { icon = "done_all", cb = function() self:markSelected(true) end },
                { icon = "download", cb = function() self:downloadSelected() end },
                { icon = "delete", cb = function() self:deleteSelected() end },
                { icon = "menu", cb = function() self:selectionMenu() end },
            } }
    elseif self.list_mode then
        -- All chapters, full screen: no header, sort and filter at hand.
        y = self:topBar{ title = entry.manga.title or "", subtitle = #(entry.chapters or {}) .. " chapters",
            back = function() self:showAllChapters(false) end,
            actions = {
                { icon = "download", cb = function() self:downloadMenu() end },
                { icon = "filter", cb = function() app:open("options", { kind = "chapters", entry = entry }) end },
                { icon = "menu", cb = function() self:overflow() end },
            } }
    else
        y = self:topBar{ title = app:sourceName(entry.source, true, entry), subtitle = self.status,
            back = function() app:pop() end,
            actions = {
                { icon = "download", cb = function() self:downloadMenu() end },
                { icon = "filter", cb = function() app:open("options", { kind = "chapters", entry = entry }) end },
                { icon = "menu", cb = function() self:overflow() end },
            } }
    end
    local bottom_h = S(74)
    local pager_h = m.pager_h
    local list_bottom = m.h - bottom_h - pager_h
    local chapters = self:chapters()
    self.list = chapters
    local row_h = S(62)
    -- Page 1 always shows the cover and title (Mihon's header); its chapter
    -- list starts just before the chapter to read next, once per visit, so
    -- the current chapter is visible without scrolling. "From the start"
    -- goes back to the full list.
    if not self.positioned and #chapters > 0 and not self.loading then
        self.positioned = true
        self.anchor = 1
        local target = app:nextToRead(entry)
        local started = entry.history or (entry.read and next(entry.read))
        if started and target then
            for i, c in ipairs(chapters) do
                if tostring(c.id) == tostring(target.id) then self.anchor = math.max(1, i - 1) end
            end
        end
    end
    if self.list_mode then
        local rows = math.max(1, math.floor((list_bottom - y) / row_h))
        self.total_pages = math.max(1, math.ceil(#chapters / rows))
        if self.list_target then
            -- Open on the page that holds the chapter to read next.
            for i, c in ipairs(chapters) do
                if tostring(c.id) == self.list_target then self.page = math.ceil(i / rows) end
            end
            self.list_target = nil
        end
        self.page = math.max(1, math.min(self.page, self.total_pages))
        local first = (self.page - 1) * rows + 1
        for i = first, math.min(#chapters, first + rows - 1) do
            self:chapterRow(chapters[i], y + (i - first) * row_h, row_h)
        end
        if #chapters == 0 then
            self:centerMessage(self.loading and "Loading chapters…" or "No chapters match the filter.", y, list_bottom - y)
        end
        self:pager(self.page, self.total_pages, list_bottom, function(p) self:goPage(p) end)
        return self:buildContinue(list_bottom + pager_h, bottom_h)
    end
    local anchor = math.min(self.anchor or 1, math.max(1, #chapters))
    local header_h = 0
    if self.page == 1 then
        header_h = self:buildHeader(y)
        self.header_h = header_h
    elseif not self.header_h then
        -- Measure the page-1 header without drawing it, so page offsets match.
        local ops, hits, widgets = self.ops, self.hits, self.widgets
        self.ops, self.hits, self.widgets = {}, {}, {}
        self.header_h = self:buildHeader(y)
        for _, w in ipairs(self.widgets) do pcall(w.free, w, true) end
        self.ops, self.hits, self.widgets = ops, hits, widgets
    end
    local list_y = y + header_h
    -- Chapter count row
    if self.page == 1 then
        local label = self.loading and "Loading chapters…" or (self.error and ("Error: " .. self.error))
            or (#(entry.chapters or {}) .. " chapters" .. (#chapters ~= #(entry.chapters or {}) and
                (" (" .. #chapters .. " shown)") or ""))
        self:text(label, m.pad, list_y, m.w - 2 * m.pad - S(40), { size = 15, bold = true, h = S(34) })
        if self.error then
            self:hit(0, list_y, m.w, S(34), function() self:fetch() end)
        elseif #chapters > 0 then
            local link = "All chapters ›"
            local lw = self:measure(link, 14, true) + S(20)
            self:border(m.w - m.edge - lw, list_y + S(2), lw, S(30), S(2), Kit.BLACK, S(8))
            self:text(link, m.w - m.edge - lw, list_y + S(2), lw, { size = 14, bold = true, h = S(30), align = "center" })
            self:hit(m.w - m.edge - lw - S(10), list_y, lw + S(10) + m.edge, S(34), function()
                self:showAllChapters(true)
            end)
        end
        list_y = list_y + S(34)
    end
    -- First page holds fewer rows because of the header.
    local first_list_y = y + (self.header_h or header_h) + S(34)
    local first_rows = math.max(1, math.floor((list_bottom - first_list_y) / row_h))
    local other_top = y
    local other_rows = math.max(1, math.floor((list_bottom - other_top) / row_h))
    local rest = #chapters - (anchor - 1)
    local total = rest <= first_rows and 1 or (1 + math.ceil((rest - first_rows) / other_rows))
    self.total_pages = total
    local first, count
    if self.page == 1 then first, count = anchor, first_rows
    else first, count = anchor + first_rows + (self.page - 2) * other_rows, other_rows end
    for i = first, math.min(#chapters, first + count - 1) do
        self:chapterRow(chapters[i], list_y + (i - first) * row_h, row_h)
    end
    if entry.chapters == nil and #chapters > 0 and not self.loading then
        self:text("Downloaded chapters only. Tap refresh to load the full list.", m.pad, list_bottom - S(60),
            m.w - 2 * m.pad, { size = 11, color = Kit.DARK })
    end
    if #chapters == 0 and not self.loading and entry.chapters then
        self:centerMessage("No chapters" .. ((next(app:pref("chapter_filter") or {}) or app:excludedScanlators(entry))
            and " match the filter." or "."),
            list_y, list_bottom - list_y)
    end
    self:pager(self.page, total, list_bottom, function(p) self:goPage(p) end)
    self:buildContinue(m.h - bottom_h, bottom_h)
end

-- Start / Resume (Mihon's floating action button)
function MangaScreen:buildContinue(by, bottom_h)
    local app, m, entry = self.app, self.m, self.entry
    self:rect(0, by, m.w, 1, Kit.GRAY)
    local next_chapter, resuming = app:nextToRead(entry)
    local label
    if next_chapter then
        label = (resuming and "Resume  " or (app:readCount(entry) > 0 and "Continue  " or "Start  ")) ..
            (next_chapter.title or "")
    elseif entry.chapters and #entry.chapters > 0 then label = "All chapters read"
    end
    if label then
        self:button(label, m.edge, by + S(10), m.w - 2 * m.edge, bottom_h - S(28), function()
            if next_chapter then app:openChapter(entry, next_chapter) end
        end, next_chapter and "filled" or "outline", next_chapter and "play" or nil)
    end
end

function MangaScreen:buildHeader(y)
    local app, m, entry = self.app, self.m, self.entry
    local manga = entry.manga
    local cover_w = math.floor(m.w * 0.30)
    local cover_h = math.floor(cover_w * 1.45)
    local cy = y + m.pad
    self:rect(m.pad, cy, cover_w, cover_h, Kit.FAINT)
    if not self:image(app:coverPath(self.entry), m.pad, cy, cover_w, cover_h) then
        self:icon("book", m.pad + math.floor((cover_w - S(40)) / 2), cy + math.floor((cover_h - S(40)) / 2), S(40))
    end
    self:border(m.pad, cy, cover_w, cover_h, 1, Kit.GRAY)
    -- Tap the cover to see it full screen.
    local cover_path = app:coverPath(self.entry)
    if cover_path then
        self:hit(m.pad, cy, cover_w, cover_h, function()
            local ImageViewer = require("ui/widget/imageviewer")
            local viewer = ImageViewer:new{ file = cover_path, fullscreen = true,
                with_title_bar = false, image_disposable = true, buttons_visible = false }
            -- A tap anywhere closes it again (KOReader's viewer would only
            -- toggle its buttons).
            function viewer:onTap() self:onClose(); return true end
            require("ui/uimanager"):show(viewer)
        end)
    end
    local tx = m.pad * 2 + cover_w
    local tw = m.w - tx - m.pad
    local th = self:textbox(manga.title or "Untitled", tx, cy, tw, S(84), { size = 19, bold = true, line_height = 0.1 })
    local ty = cy + math.min(th, S(84)) + S(6)
    local author = manga.author or manga.artist
    if author and author ~= "" then
        if manga.artist and manga.author and manga.artist ~= manga.author then author = manga.author .. ", " .. manga.artist end
        self:text(author, tx, ty, tw, { size = 13, color = Kit.DARK }); ty = ty + S(22)
    end
    local status = STATUS[manga.status or ""] or (manga.status and tostring(manga.status))
    local missing = app:sourceMissing(entry)
    self:text((status and (status .. " • ") or "") .. app:sourceName(entry.source, true, entry), tx, ty, tw, { size = 13, color = Kit.DARK })
    ty = ty + S(22)
    if entry.favorite then
        local unread, dl = app:unreadCount(entry), app:downloadedCount(entry)
        self:text(string.format("%d unread • %d downloaded", unread, dl), tx, ty, tw, { size = 13, color = Kit.DARK })
    end
    local by = cy + cover_h + m.pad
    -- Action buttons: library, tracking, categories, reader mode.
    local bh = S(56)
    local actions = {
        { icon = entry.favorite and "heart" or "heart_border", label = entry.favorite and "In library" or "Add to library",
          cb = function() self:toggleFavorite() end },
        { icon = "tracking", label = self:trackingLabel(), cb = function() app:open("tracking", { entry = entry }) end },
        { icon = "label", label = "Categories", cb = function() app:open("categories", { assign = { entry } }) end },
        { icon = "book", label = self:modeLabel(), cb = function() self:readerModeMenu() end },
    }
    local aw = math.floor((m.w - 2 * m.pad) / #actions)
    for i, a in ipairs(actions) do
        local ax = m.pad + (i - 1) * aw
        self:icon(a.icon, ax + math.floor((aw - S(24)) / 2), by + S(4), S(24))
        self:text(a.label, ax, by + S(32), aw, { size = 11, bold = i == 1 and entry.favorite, align = "center" })
        self:hit(ax, by, aw, bh, a.cb)
    end
    by = by + bh + S(4)
    if missing then
        -- The source is missing: say so, and offer the way forward.
        local gh = S(54)
        local bw = S(104)
        self:border(m.pad, by, m.w - 2 * m.pad, gh, 1, Kit.GRAY)
        self:icon("info", m.pad + S(10), by + math.floor((gh - S(24)) / 2), S(24))
        local gx = m.pad + S(44)
        local gw = m.w - m.pad - gx - bw - S(16)
        self:text(app:missingText(entry.source, entry), gx, by + S(7), gw, { size = 14, bold = true })
        local fix = app:sourceFix(entry.source, entry)
        local cfg = app:suwayomiConfig()
        -- Not known yet whether the server has it: the tap reads its list first.
        local offer = fix or (cfg and cfg.url and app.extensions and not app.extensions:hasFullList())
        local line = app:sourceName(entry.source, true, entry)
        if fix and fix.ext then line = "On the server: " .. tostring(fix.ext.name)
        elseif fix then line = line .. " is installed" end
        self:text(line, gx, by + S(29), gw, { size = 12, color = Kit.DARK })
        -- One tap gets it (Migrate stays in the menu).
        if offer then
            self:button("Install source", m.w - m.pad - bw - S(8), by + S(8), bw, gh - S(16), function() self:getSource() end, "filled")
        else
            self:button("Migrate", m.w - m.pad - bw - S(8), by + S(8), bw, gh - S(16), function() self:migrate() end, "filled")
        end
        by = by + gh + S(8)
    end
    -- Description, 3 lines; tap for the full text.
    local desc = manga.description
    if (not desc or desc == "") and self.loading then desc = "Loading…" end
    if desc and desc ~= "" then
        local dh = S(58)
        self:textbox(desc, m.pad, by, m.w - 2 * m.pad, dh, { size = 13, color = Kit.DARK, line_height = 0.1 })
        self:hit(0, by, m.w, dh, function() self:showDescription(desc) end)
        by = by + dh + S(2)
    end
    if manga.genres and #manga.genres > 0 then
        self:text(table.concat(manga.genres, " · "), m.pad, by, m.w - 2 * m.pad, { size = 12, color = Kit.DARK })
        by = by + S(22)
    end
    self:rect(0, by + S(2), m.w, 1, Kit.LIGHT)
    return by + S(6) - y
end

-- The whole description: only a Close button under it (no Find or jump
-- buttons of KOReader's text viewer).
function MangaScreen:showDescription(desc)
    local manga = self.entry.manga
    local viewer
    viewer = TextViewer:new{ title = manga.title or "", text = desc ..
        (manga.genres and #manga.genres > 0 and ("\n\n" .. table.concat(manga.genres, " · ")) or "") ..
        (manga.url and ("\n\n" .. manga.url) or ""),
        buttons_table = { { { text = "Close", callback = function() viewer:onClose() end } } } }
    UIManager:show(viewer)
    return viewer
end

function MangaScreen:trackingLabel()
    local n = 0
    for _ in pairs(self.entry.trackers or {}) do n = n + 1 end
    return n > 0 and (n .. " tracker" .. (n > 1 and "s" or "")) or "Tracking"
end
function MangaScreen:modeLabel()
    local mode = self.entry.viewer or self.app:pref("reader_mode")
    return ({ ltr = "Left to right", rtl = "Right to left", vertical = "Vertical", webtoon = "Webtoon" })[mode] or "Reader"
end

function MangaScreen:chapterRow(chapter, y, h)
    local app, m, entry = self.app, self.m, self.entry
    local id = tostring(chapter.id)
    local read = entry.read and entry.read[id]
    local bookmarked = entry.bookmarks and entry.bookmarks[id]
    local selected = self.selected[id]
    local icon_w = S(46)
    local x = m.pad
    if selected then self:rect(0, y, m.w, h, Kit.LIGHT) end
    if bookmarked then
        self:icon("bookmark", x - S(4), y + S(8), S(16)); x = x + S(14)
    end
    local tw = m.w - x - icon_w - m.pad
    self:text(chapter.title or ("Chapter " .. tostring(chapter.number or "?")), x, y + S(8), tw,
        { size = 15, bold = not read, color = read and Kit.MID or Kit.BLACK })
    local parts = {}
    local date = fmt_date(chapter.date_upload)
    if date then parts[#parts + 1] = date end
    if chapter.scanlator and chapter.scanlator ~= "" then parts[#parts + 1] = chapter.scanlator end
    local last = entry.last_page and entry.last_page[id]
    if last and not read then parts[#parts + 1] = "Page " .. last end
    if entry.fetched and (entry.fetched[id] or 0) > 0 and not read then parts[#parts + 1] = "NEW" end
    if #parts > 0 then
        self:text(table.concat(parts, " • "), x, y + S(34), tw, { size = 12, color = read and Kit.MID or Kit.DARK })
    end
    -- Download state on the right.
    local ix = m.w - m.pad - S(30)
    local iy = y + math.floor((h - S(28)) / 2)
    local job = app:jobFor(entry, id)
    -- Chapters read online (temporary) keep the download button: tapping it keeps them.
    local downloaded = app:isKept(entry, id)
    if downloaded then
        self:icon("downloaded", ix, iy, S(28))
    elseif job and job.status == "downloading" then
        local label = (job.total and job.total > 0) and (math.floor(100 * (job.done or 0) / job.total) .. "%") or "…"
        self:text(label, ix - S(10), y, S(48), { size = 12, bold = true, h = h, align = "center" })
    elseif job and job.status == "queued" then
        self:icon("queued", ix, iy, S(28))
    elseif job and job.status == "failed" then
        self:icon("error", ix, iy, S(28))
    else
        self:icon("download", ix, iy, S(28))
    end
    self:rect(m.pad, y + h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
    self:hit(0, y, m.w - icon_w - m.pad, h, function()
        if next(self.selected) then return self:toggle(id) end
        app:openChapter(entry, chapter)
    end, function() self:toggle(id) end)
    self:hit(m.w - icon_w - m.pad, y, icon_w + m.pad, h, function()
        if next(self.selected) then return self:toggle(id) end
        self:downloadIconTap(chapter, job, downloaded)
    end, function() self:toggle(id) end)
end

function MangaScreen:downloadIconTap(chapter, job, downloaded)
    local app, entry = self.app, self.entry
    if downloaded then
        app:menu(chapter.title or "Chapter", {
            { text = "Read", callback = function() app:openChapter(entry, chapter) end },
            { text = "Delete download", callback = function()
                app:deleteDownloads(entry, { chapter.id }); self:refresh() end },
            { text = "Saved at: " .. tostring(downloaded.path), enabled = false },
        })
    elseif job and job.temporary and (job.status == "queued" or job.status == "downloading") then
        -- Being read online: the download button keeps it, nothing to ask.
        app:downloadChapters(entry, { chapter }, { quiet = true })
        self:refresh()
    elseif job and (job.status == "queued" or job.status == "downloading") then
        app:menu(chapter.title or "Chapter", {
            { text = "Cancel download", callback = function() app.queue:cancel(job.id); self:refresh() end },
            { text = "Open download queue", callback = function() app:open("downloads") end },
        })
    elseif job and job.status == "failed" then
        app:menu("Download failed", {
            { text = tostring(job.error or job.message or "Unknown error"), enabled = false },
            { text = "Retry", callback = function() app.queue:retry(job.id); self:refresh() end },
        })
    else
        -- Start at once; the icon turns into the progress (queued, then %).
        app:downloadChapters(entry, { chapter }, { quiet = true })
        self:refresh()
    end
end

function MangaScreen:toggle(id)
    self.selected[id] = not self.selected[id] or nil
    self:refresh()
end

-- The full-screen chapter list ("All chapters"), opened at the page with
-- the chapter to read next; back returns to the manga page.
-- Back shows the manga page as it was drawn: rebuilding it sorted every
-- chapter, checked every downloaded file on disk and laid out the
-- description again, which took long on a Kobo. The kept page is dropped as
-- soon as something else rebuilds the screen (see rebuild above).
function MangaScreen:showAllChapters(on)
    if on then
        if not self.list_mode and self.page == 1 and not next(self.selected) and not self.loading then
            self.kept_page = { ops = self.ops, hits = self.hits, widgets = self.widgets, list = self.list,
                total_pages = self.total_pages, gen = self.app.lib_gen }
            self.ops, self.hits, self.widgets = {}, {}, {}
        end
        self.list_mode = true
        self.page = 1
        local target = self.app:nextToRead(self.entry)
        self.list_target = target and tostring(target.id) or nil
        self.paging = true
        self:refresh()
        self.paging = nil
        return
    end
    self.list_mode = nil
    self.page = 1
    local kept = self.kept_page
    if kept and kept.gen == self.app.lib_gen and not self.closed and Kit.keepImages(kept.ops) then
        self.kept_page = nil
        self:clear()
        self.ops, self.hits, self.widgets = kept.ops, kept.hits, kept.widgets
        self.list, self.total_pages = kept.list, kept.total_pages
        UIManager:setDirty(self, "ui")
        return
    end
    self:refresh()
end

function MangaScreen:dropPage()
    local kept = self.kept_page
    self.kept_page = nil
    if kept then
        for _, widget in ipairs(kept.widgets) do pcall(widget.free, widget, true) end
    end
end

function MangaScreen:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self.paging = self.list_mode
    self:refresh("partial")
    self.paging = nil
end

function MangaScreen:selectedChapters()
    local list = {}
    for _, c in ipairs(self.entry.chapters or {}) do
        if self.selected[tostring(c.id)] then list[#list + 1] = c end
    end
    return list
end
local function ids(chapters)
    local out = {}
    for _, c in ipairs(chapters) do out[#out + 1] = tostring(c.id) end
    return out
end
function MangaScreen:markSelected(value)
    self.app:markRead(self.entry, ids(self:selectedChapters()), value)
    self.selected = {}
    self:refresh()
end
function MangaScreen:bookmarkSelected()
    local list = self:selectedChapters()
    local all = true
    for _, c in ipairs(list) do
        if not (self.entry.bookmarks and self.entry.bookmarks[tostring(c.id)]) then all = false end
    end
    self.app:toggleBookmark(self.entry, ids(list), not all)
    self.selected = {}
    self:refresh()
end
function MangaScreen:downloadSelected()
    self.app:downloadChapters(self.entry, self:selectedChapters())
    self.selected = {}
    self:refresh()
end
function MangaScreen:deleteSelected()
    self.app:deleteDownloads(self.entry, ids(self:selectedChapters()))
    self.selected = {}
    self:refresh()
end
function MangaScreen:selectionMenu()
    local app = self.app
    app:menu("Chapters", {
        { text = "Mark as unread", callback = function() self:markSelected(false) end },
        { text = "Mark previous as read", callback = function()
            -- Everything older than the oldest selected chapter.
            local asc = app.sortChapters(self.entry.chapters or {}, false)
            local first_index
            for i, c in ipairs(asc) do
                if self.selected[tostring(c.id)] then first_index = i; break end
            end
            local list = {}
            for i = 1, (first_index or 1) - 1 do list[#list + 1] = tostring(asc[i].id) end
            app:markRead(self.entry, list, true)
            self.selected = {}
            self:refresh()
        end },
        { text = "Select all", callback = function()
            for _, c in ipairs(self.list or {}) do self.selected[tostring(c.id)] = true end
            self:refresh()
        end },
        { text = "Select range between first and last selected", callback = function()
            local first, last
            for i, c in ipairs(self.list or {}) do
                if self.selected[tostring(c.id)] then first = first or i; last = i end
            end
            if first then
                for i = first, last do self.selected[tostring(self.list[i].id)] = true end
            end
            self:refresh()
        end },
        { text = "Invert selection", callback = function()
            for _, c in ipairs(self.list or {}) do
                local id = tostring(c.id)
                self.selected[id] = not self.selected[id] or nil
            end
            self:refresh()
        end },
    })
end

function MangaScreen:toggleFavorite()
    local app, entry = self.app, self.entry
    if entry.favorite then
        app:askRemoveFromLibrary({ entry }, function()
            if not self.closed then self:refresh() end
        end)
    else
        app:setFavorite(entry, true)
        if #app.categories > 0 and not app:pref("skip_category_prompt") then
            app:open("categories", { assign = { entry } })
        else
            self:refresh()
        end
    end
end

-- The next `n` unread chapters in reading order.
function MangaScreen:unreadChapters(n)
    local app, entry = self.app, self.entry
    local out = {}
    for _, c in ipairs(app:visibleChapters(entry, app.sortChapters(entry.chapters or {}, false))) do
        if #out >= n then break end
        local id = tostring(c.id)
        if not (entry.read and entry.read[id]) and not app:isKept(entry, id) then out[#out + 1] = c end
    end
    return out
end

-- Mihon's download menu: the next unread chapters, all unread, or delete
-- the read ones.
function MangaScreen:downloadMenu()
    local app = self.app
    local function q(list)
        if #list == 0 then return app:toast("No unread chapters left to download") end
        app:downloadChapters(self.entry, list)
        self:refresh()
    end
    app:menu("Download", {
        { text = "Next chapter", callback = function() q(self:unreadChapters(1)) end },
        { text = "Next 5 chapters", callback = function() q(self:unreadChapters(5)) end },
        { text = "Next 10 chapters", callback = function() q(self:unreadChapters(10)) end },
        { text = "Next 25 chapters", callback = function() q(self:unreadChapters(25)) end },
        { text = "All unread", callback = function() q(self:unreadChapters(math.huge)) end },
        { text = "Delete read", callback = function() self:deleteRead() end },
    })
end

function MangaScreen:deleteRead()
    local app = self.app
    local list, bytes = app:readDownloads(self.entry)
    if #list == 0 then return app:toast("No read chapters are downloaded") end
    local Storage = dofile(HERE .. "../storage.lua")
    app:confirm("Delete " .. #list .. " read chapter" .. (#list == 1 and "" or "s") .. "?\nThis frees "
        .. Storage.size(bytes) .. ".", "Delete", function()
        local n = app:deleteDownloads(self.entry, list, true)
        app:toast(n .. " downloaded chapter" .. (n == 1 and "" or "s") .. " deleted")
        if not self.closed then self:refresh() end
    end)
end

function MangaScreen:readerModeMenu()
    local app, entry = self.app, self.entry
    local function set(mode)
        entry.viewer = mode
        app:save(entry)
        self:refresh()
    end
    app:menu("Reading mode for this manga", {
        { text = "Default (" .. app:pref("reader_mode") .. ")", callback = function() set(nil) end },
        { text = "Left to right (paged)", callback = function() set("ltr") end },
        { text = "Right to left (manga)", callback = function() set("rtl") end },
        { text = "Vertical (paged scroll)", callback = function() set("vertical") end },
        { text = "Webtoon (continuous, fit width)", callback = function() set("webtoon") end },
    })
end

function MangaScreen:overflow()
    local app, entry = self.app, self.entry
    app:menu(entry.manga.title or "Manga", {
        { text = "Refresh chapters and details", callback = function() self:fetch() end },
        { text = "Edit categories", callback = function() app:open("categories", { assign = { entry } }) end },
        { text = "Tracking", callback = function() app:open("tracking", { entry = entry }) end },
        { text = "Migrate to another source", callback = function() self:migrate() end },
        { text = "Mark all as read", callback = function()
            app:markRead(entry, ids(entry.chapters or {}), true); self:refresh() end },
        { text = "Delete all downloads", callback = function()
            local _, count = app:downloadUsage(entry)
            if count == 0 then return app:toast("No downloaded chapters") end
            app:confirm("Delete " .. count .. " downloaded chapter" .. (count == 1 and "" or "s") .. "?", "Delete", function()
                local n = app:deleteAllDownloads(entry)
                app:toast(n .. " downloaded chapter" .. (n == 1 and "" or "s") .. " deleted")
                self:refresh()
            end)
        end },
        { text = "Show source link", enabled = entry.manga.url ~= nil, callback = function()
            app:message(entry.manga.url)
        end },
    })
end

return MangaScreen
