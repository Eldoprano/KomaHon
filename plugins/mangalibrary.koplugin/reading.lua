-- Bridges the manga UI and KOReader's reader: open a chapter, remember the
-- page (history), mark read at the end, offer the next chapter like Mihon's
-- chapter transition, and come back to the manga page when the reader closes.
local Event = require("ui/event")
local lfs = require("libs/libkoreader-lfs")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Reader = dofile(HERE .. "reader.lua")

local Reading = {}
Reading.PRELOAD_DELAY = 2 -- seconds after a chapter opened
Reading.FREE_BELOW_MB = 64 -- available memory below which caches are freed when a chapter opens

-- "Opening Chapter 12…" card: shown from the tap until the reader is ready
-- (Reading.openDone), so the manga page left on screen meanwhile (~3 s on a
-- Glo) takes no taps. The read-online wait card is reused when it is still
-- up (ui/progresspopup.lua: Popup.adopt).
function Reading.openingTitle(chapter)
    return "Opening " .. tostring(chapter and chapter.title or "chapter") .. "…"
end

function Reading.openDone(app)
    local popup = app.opening_popup
    app.opening_popup = nil
    if popup then popup:finish() end
end

-- The reader did not come up: close the card, say so, and bring the manga
-- screens back if the reader is not there.
function Reading.openFailed(app, why)
    local popup = app.opening_popup
    app.opening_popup = nil
    if popup then popup:dismiss(false) end
    local ReaderUI = require("apps/reader/readerui")
    if not ReaderUI.instance and #app.stack == 0 and app.return_stack then
        app.return_pending = true
        Reading.restore(app)
    end
    app:message("Could not open the chapter.\n" .. tostring(why or ""))
end

-- Switching to another chapter inside the reader replaces app.reading
-- before KOReader closes the old document, so the close hook no longer
-- knows the old chapter: save its page here first.
local function leave(app)
    local old = app.reading
    local entry = old and app.library[old.key]
    if entry and old.page then app:recordHistory(entry, old.chapter_id, old.page) end
end

function Reading.showOpening(app, chapter)
    if app.opening_popup then return app.opening_popup end
    local Popup = dofile(HERE .. "ui/progresspopup.lua")
    local popup = Popup.adopt() or Popup.show{ title = Reading.openingTitle(chapter), detail = "Opening the reader…" }
    popup:opening(app, function() Reading.openFailed(app, "It took too long.") end)
    return popup
end

-- Called from the manga UI.
function Reading.open(app, entry, chapter, record)
    local key = app:entryKey(entry)
    app.pending_open = nil
    if lfs.attributes(record.path, "mode") ~= "file" then
        local popup = app.opening_popup or dofile(HERE .. "ui/progresspopup.lua").adopt()
        app.opening_popup = nil
        if popup then popup:dismiss(false) end
        app:message("Could not open the chapter: its file is missing.")
        return false
    end
    leave(app)
    app.reading = { key = key, chapter_id = tostring(chapter.id), path = record.path,
        stream = record.stream }
    app.last_reading = app.reading
    app.return_stack = app.stack
    -- Hide manga screens while reading; they are restored afterwards.
    for i = #app.stack, 1, -1 do UIManager:close(app.stack[i]) end
    app.stack = {}
    app.covers:stop()
    -- The manga screens are gone: when memory is short, so are their covers
    -- and chapter lists (the reader needs the room for pages).
    local Memory = dofile(HERE .. "memory.lua")
    if Memory.low(Reading.FREE_BELOW_MB) then
        Memory.log("low when opening a chapter")
        Memory.free(true)
    end
    app:recordHistory(entry, chapter.id, entry.last_page and entry.last_page[tostring(chapter.id)])
    local ReaderUI = require("apps/reader/readerui")
    local resume = app:resumePage(entry, chapter.id)
    if ReaderUI.instance then
        -- Seamless switch when already reading (next chapter).
        ReaderUI.instance:switchDocument(record.path, true, function(ui)
            Reading.configure(app, ui, resume)
            Reading.openDone(app)
        end)
        return true
    end
    Reading.showOpening(app, chapter)
    -- Seamless: no "Opening file '…'" popup. That also skips the full
    -- refresh, so ask for one once the page is configured (no ghosting
    -- from the manga screen).
    local ok, err = pcall(ReaderUI.showReader, ReaderUI, record.path, nil, true, nil, function(ui)
        Reading.configure(app, ui, resume)
        Reading.openDone(app)
        UIManager:setDirty(nil, "full")
    end)
    if not ok then
        logger.warn("mangalibrary: could not open", err)
        Reading.openFailed(app, err)
        return false
    end
    return true
end

local function current(app, ui)
    local reading = app.reading
    if not reading or not ui or not ui.document then return nil end
    if ui.document.file ~= reading.path then return nil end
    local entry = app.library[reading.key]
    if not entry then return nil end
    return reading, entry
end

-- The KomaHon chapter open in this reader: reading state and library entry.
Reading.current = current

-- How a manga opens: its own fit and rotation (set from the reader menu),
-- else the defaults under Settings → Reader.
function Reading.fit(app, entry)
    local fit = entry and entry.reader_fit
    if fit ~= "page" and fit ~= "width" then fit = app:pref("reader_fit") end
    return fit == "width" and "width" or "page"
end

function Reading.rotated(app, entry)
    local rotate = entry and entry.reader_rotate
    if rotate == nil then rotate = app:pref("reader_rotate") end
    return rotate == true
end

-- Turn the screen to landscape (rotated) or portrait when it is not
-- already; the landscape side is the one the reader menu's Rotate picks.
-- (KOReader's file browser turns back to its own rotation afterwards.)
function Reading.applyRotation(app, ui, entry)
    local Screen = require("device").screen
    local mode = Screen:getRotationMode()
    local landscape = mode % 2 == 1
    if Reading.rotated(app, entry) == landscape then return false end
    local new = landscape and (mode - 1) or (mode + 1)
    local ok, err = pcall(function() ui:handleEvent(Event:new("SetRotationMode", new)) end)
    if not ok then logger.warn("mangalibrary: rotation", err) end
    return ok
end

-- KOReader warns for 5 s when continuous view starts with a whole-page zoom.
-- The zoom is set to page width first, so its note never shows; Vertical
-- with Fit page gets KomaHon's own note once, which stays until tapped.
Reading.SCROLL_FIT_HINT = "Vertical scrolling works best with Fit width (in the reader menu).\n\n" ..
    "With Fit page, a page can shift a little when you turn it."
function Reading.applyMode(app, ui, entry)
    local mode = (entry and entry.viewer) or app:pref("reader_mode")
    local ok, err = pcall(function()
        if mode == "webtoon" or mode == "vertical" then
            local fit = (mode == "webtoon" or Reading.fit(app, entry) == "width") and "pagewidth" or "page"
            if ui.view and ui.view.page_scroll ~= true then
                ui.zooming:onSetZoomMode("pagewidth")
                ui:handleEvent(Event:new("SetScrollMode", true))
                if fit == "page" and not app:pref("scroll_fit_hint_seen") then
                    app:setPref("scroll_fit_hint_seen", true)
                    UIManager:show(InfoMessage:new{ text = Reading.SCROLL_FIT_HINT })
                end
            end
            ui.zooming:onSetZoomMode(fit)
        else
            if ui.view and ui.view.page_scroll then ui:handleEvent(Event:new("SetScrollMode", false)) end
            ui.zooming:onSetZoomMode(Reading.zoomName(app, Reading.fit(app, entry) == "width" and "pagewidth" or "page"))
        end
        if ui.view then ui.view.inverse_reading_order = (mode == "rtl") end
    end)
    if not ok then logger.warn("mangalibrary: reader mode", err) end
    return mode
end

-- Runs after the document opened (fresh ReaderUI).
function Reading.configure(app, ui, page)
    local _, entry = current(app, ui)
    Reading.applyRotation(app, ui, entry)
    local mode = Reading.applyMode(app, ui, entry)
    Reader.configure(ui, page, Reading.readerOpts(app, mode, ui, entry))
    Reading.hook(app, ui)
end

-- "Crop white borders": fit the content, not the page. Paged modes only.
function Reading.zoomName(app, name)
    if not app:pref("crop_borders") then return name end
    return name == "pagewidth" and "contentwidth" or name == "page" and "content" or name
end

function Reading.readerOpts(app, mode, ui, entry)
    local scroll = mode == "webtoon" or mode == "vertical"
    local fit = (mode == "webtoon" or Reading.fit(app, entry) == "width") and "pagewidth" or "page"
    -- Every (re)configuration comes through here: set the border search.
    if ui and ui.document then
        dofile(HERE .. "autocrop.lua").install(ui.document, not scroll and app:pref("crop_borders") == true,
            app:pref("crop_noise"))
    end
    return { rtl = mode == "rtl", double_tap_zoom = app:pref("double_tap_zoom") ~= false,
        scroll = scroll,
        fit = scroll and fit or Reading.zoomName(app, fit),
        on_menu = ui and function() Reading.showMenu(app, ui) end or nil }
end

local MODE_LABELS = { ltr = "Left to right", rtl = "Right to left", vertical = "Vertical", webtoon = "Webtoon" }

-- Reapply the reader configuration after a mode or fit change.
local function reconfigure(app, ui, entry)
    local mode = Reading.applyMode(app, ui, entry)
    Reader.configure(ui, nil, Reading.readerOpts(app, mode, ui, entry))
end

-- KOReader's page browser, for one chapter (one CBZ, no table of contents):
--  * no bottom ribbon (the book map strip with chapter ticks and the
--    current-page arrow): it means nothing here. The thumbnail grid gets
--    its height; the ribbon is neither drawn nor tappable.
--  * the grid is page-aligned: it opens on the grid page that holds the
--    current page (pages 1-12, 13-24, ... with 4 x 3), page 1 top-left,
--    instead of putting the current page at the end of the first row.
-- Only this widget changes; KOReader's own page browser stays as it is.
local KomaPageBrowser
function Reading.PageBrowser()
    if KomaPageBrowser then return KomaPageBrowser end
    local PageBrowserWidget = require("ui/widget/pagebrowserwidget")
    local BookMapRow = require("ui/widget/bookmapwidget").BookMapRow
    local Screen = require("device").screen
    local B = PageBrowserWidget:extend{}
    -- The ribbon height, as PageBrowserWidget:updateLayout computes it.
    function B:ribbonHeight()
        local spans = self.ui.doc_settings:readSetting("page_browser_toc_depth") or self.max_toc_depth or 0
        if self.ui.handmade and self.ui.handmade:isHandmadeTocEnabled() then
            spans = self.ui.doc_settings:readSetting("page_browser_toc_depth_handmade_toc") or self.max_toc_depth or 0
        end
        local stats = self.ui.statistics and self.ui.statistics:isEnabled()
        local ratio = (not stats and spans > 0) and 0.2 or 1
        return math.ceil((spans + ratio + 1) * self.span_height + 2 * BookMapRow.pages_frame_border)
    end
    -- updateLayout sizes the grid as screen height minus title bar minus
    -- ribbon: lay it out for a screen taller by the ribbon, so the grid
    -- fills the real screen, then take the ribbon out of the layout.
    function B:updateLayout()
        local h = Screen:getHeight()
        self.dimen.h = h + self:ribbonHeight()
        local ok, err = pcall(PageBrowserWidget.updateLayout, self)
        self.dimen.h = h
        if not ok then error(err, 0) end
        self.koma_row_height = self.row_height
        local frame = self[1]
        if frame then
            frame.height = h
            local group = frame[1]
            if group and group[#group] == self.row then table.remove(group) end
        end
    end
    function B:update()
        -- First thumbnail = first page of the grid page holding the focus.
        self.focus_page_shift = 0
        if not self.koma_aligned then
            self.koma_aligned = true
            local per = math.max(1, self.nb_grid_items or 1)
            local cur = math.max(1, math.min(self.cur_page or 1, self.nb_pages or 1))
            self.focus_page = math.floor((cur - 1) / per) * per + 1
        end
        -- (called from a gesture below: build the hidden ribbon as usual)
        local saved = self.row_height
        self.row_height = self.koma_row_height or saved
        local ok, err = pcall(PageBrowserWidget.update, self)
        self.row_height = saved
        if not ok then error(err, 0) end
    end
    -- No view finder over the (gone) ribbon.
    function B:paintTo(bb, x, y)
        return require("ui/widget/container/inputcontainer").paintTo(self, bb, x, y)
    end
    -- The bottom of the screen is thumbnails now, not the ribbon: its
    -- gesture zone (y > screen height - row_height) is switched off.
    local function no_ribbon(method)
        return function(self, ...)
            local h = self.row_height
            self.row_height = -math.huge
            local ok, res = pcall(PageBrowserWidget[method], self, ...)
            self.row_height = h
            if not ok then error(res, 0) end
            return res
        end
    end
    B.onTap, B.onSwipe = no_ribbon("onTap"), no_ribbon("onSwipe")
    -- A long press on a thumbnail would toggle a bookmark (KOReader's
    -- page browser); nothing in KomaHon uses that, so it does nothing.
    function B:onHold() return true end
    KomaPageBrowser = B
    return B
end

-- The compact Mihon-style menu (centre tap) instead of KOReader's menus.
-- All pages of the chapter as thumbnails (KOReader's page browser), four
-- columns by default; tapping one goes there. Pages still downloading show
-- the "still downloading" placeholder, and going to one just waits for it.
function Reading.showPages(app, ui)
    if not (ui and ui.thumbnail and ui.document) then return end
    if G_reader_settings:hasNot("page_browser_nb_cols") then
        G_reader_settings:saveSetting("page_browser_nb_cols", 4)
        G_reader_settings:saveSetting("page_browser_nb_rows", 3)
    end
    local reading = app.reading
    -- A chapter still downloading: the preview shows placeholders for pages
    -- that arrived after it was built. Bring them in first (reopens the
    -- reader at this page), then show the grid.
    local stream = reading and reading.stream
    if stream and not stream.reopening and stream:hasNew() then
        local ok = pcall(stream.build, stream)
        if ok then
            stream.after_reopen = function(new_ui) Reading.showPages(app, new_ui) end
            return stream:reopen(ui, ui.paging and ui.paging.current_page or reading.page)
        end
    end
    local browser = Reading.PageBrowser():new{ ui = ui }
    if reading then
        reading.page_browser = browser
        local onClose = browser.onClose
        browser.onClose = function(w, ...)
            if reading.page_browser == w then reading.page_browser = nil end
            return onClose(w, ...)
        end
    end
    UIManager:show(browser)
end

function Reading.showMenu(app, ui)
    local reading, entry = current(app, ui)
    if not reading then return ui.menu:onTapShowMenu() end
    local chapter = app:chapterById(entry, reading.chapter_id) or {}
    local okc, total = pcall(ui.document.getPageCount, ui.document)
    local mode = entry.viewer or app:pref("reader_mode") or "ltr"
    local ReaderMenu = dofile(HERE .. "ui/readermenu.lua")
    ReaderMenu.show{
        title = entry.manga.title, subtitle = chapter.title or "",
        page = reading.page or (ui.paging and ui.paging.current_page) or 1,
        total = okc and total or 1,
        bookmarked = entry.bookmarks and entry.bookmarks[reading.chapter_id] and true or false,
        mode_label = MODE_LABELS[mode] or "Mode",
        fit_label = Reading.fit(app, entry) == "width" and "Fit width" or "Fit page",
        on_back = function() Reading.backToManga(app, ui) end,
        on_prev = function() Reading.gotoChapter(app, ui, -1) end,
        on_next = function() Reading.gotoChapter(app, ui, 1) end,
        on_page = function(n) ui:handleEvent(Event:new("GotoPage", n)) end,
        on_bookmark = function()
            app:toggleBookmark(entry, { reading.chapter_id }, not (entry.bookmarks and entry.bookmarks[reading.chapter_id]))
        end,
        on_mode = function()
            local items = {}
            for _, key in ipairs({ "ltr", "rtl", "vertical", "webtoon" }) do
                items[#items + 1] = { text = (key == mode and "✓ " or "") .. MODE_LABELS[key], callback = function()
                    entry.viewer = key; app:save(entry)
                    reconfigure(app, ui, entry)
                end }
            end
            app:menu("Reading mode for this manga", items)
        end,
        -- Fit and rotation stay with this manga (the defaults are in Settings).
        on_fit = function()
            entry.reader_fit = Reading.fit(app, entry) == "width" and "page" or "width"
            app:save(entry)
            reconfigure(app, ui, entry)
        end,
        on_pages = function() Reading.showPages(app, ui) end,
        on_rotate = function()
            entry.reader_rotate = not Reading.rotated(app, entry)
            app:save(entry)
            Reading.applyRotation(app, ui, entry)
        end,
        on_more = function()
            local page = reading.page or (ui.paging and ui.paging.current_page) or 1
            local items = {
                { text = "Use page " .. page .. " as cover", callback = function()
                    local ok, err = app:setCoverFromPage(entry, reading.path or ui.document.file, page)
                    app:toast(ok and "Cover changed" or ("Could not change the cover: " .. tostring(err)))
                end },
            }
            if app:hasCustomCover(entry) then
                items[#items + 1] = { text = "Back to the original cover", callback = function()
                    app:clearCustomCover(entry)
                    app:toast("Original cover restored")
                end }
            end
            items[#items + 1] = { text = "Reader settings", callback = function() ui.menu:onShowMenu() end }
            app:menu(entry.manga.title, items)
        end,
    }
end

-- Installs end-of-chapter + close hooks on this ReaderUI instance.
function Reading.hook(app, ui)
    if ui._mangalibrary_hooked then return end
    ui._mangalibrary_hooked = true
    local status = ui.status
    if status then
        local original = status.onEndOfBook
        status.onEndOfBook = function(this, ...)
            if current(app, ui) then return Reading.endOfChapter(app, ui) end
            return original(this, ...)
        end
    end
end

function Reading.onPageUpdate(app, ui, page)
    local reading, entry = current(app, ui)
    if not reading then return end
    -- KOReader flips through pages while computing zoom during load; only
    -- count pages once the document reported ReaderReady.
    if not reading.ready then return end
    reading.page = page
    -- Reading while the chapter downloads: swap in pages as they arrive.
    if reading.stream then reading.stream:onPage(ui, page) end
    local okc, total = pcall(ui.document.getPageCount, ui.document)
    if not okc then total = nil end
    if total and page >= total and not (entry.read and entry.read[reading.chapter_id]) then
        -- Reaching the last page counts as read (Mihon does the same).
        app:markRead(entry, { reading.chapter_id }, true, { from_reader = true })
    end
    -- Throttle writes: history is saved when the page settles or on close.
    if reading.save_scheduled then return end
    reading.save_scheduled = true
    UIManager:scheduleIn(3, function()
        reading.save_scheduled = false
        if app.reading == reading then app:recordHistory(entry, reading.chapter_id, reading.page) end
    end)
end

function Reading.endOfChapter(app, ui)
    local reading, entry = current(app, ui)
    if not reading then return end
    if not (entry.read and entry.read[reading.chapter_id]) then
        app:markRead(entry, { reading.chapter_id }, true, { from_reader = true })
    end
    local chapter = app:chapterById(entry, reading.chapter_id) or { id = reading.chapter_id }
    local next_chapter = app:nextChapter(entry, chapter)
    local policy = app:pref("open_next_at_end")
    local function open_next()
        if not next_chapter then return end
        local record = app:isDownloaded(entry, next_chapter.id)
        if record then
            app.reading = { key = reading.key, chapter_id = tostring(next_chapter.id), path = record.path }
            app.last_reading = app.reading
            app:recordHistory(entry, next_chapter.id, nil)
            ui:switchDocument(record.path, true, function(new_ui)
                Reading.configure(app, new_ui, nil)
            end)
        else
            app.pending_next = { key = reading.key, chapter = next_chapter }
            app.return_pending = true
            ui:onHome()
        end
    end
    if next_chapter and policy == "always" then
        UIManager:nextTick(open_next)
        return true
    end
    -- Mihon-style transition page: tap anywhere for the next chapter.
    local Transition = dofile(HERE .. "ui/transition.lua")
    Transition.show{
        finished = chapter, next = next_chapter,
        downloaded = next_chapter and app:isDownloaded(entry, next_chapter.id) and true or false,
        rtl = ui.view and ui.view.inverse_reading_order or false,
        on_next = open_next,
        on_back = function() Reading.backToManga(app, ui) end,
        on_stay = function() end,
    }
    return true
end

-- Previous/next chapter from inside the reader (menu or gesture).
function Reading.gotoChapter(app, ui, delta)
    local reading, entry = current(app, ui)
    if not reading then return false end
    local list = app:visibleChapters(entry, app.sortChapters(entry.chapters or {}, false))
    local index
    for i, c in ipairs(list) do if tostring(c.id) == reading.chapter_id then index = i end end
    local target = index and list[index + delta]
    if not target then
        app:toast(delta > 0 and "This is the last chapter" or "This is the first chapter")
        return true
    end
    if delta > 0 and not (entry.read and entry.read[reading.chapter_id]) then
        app:markRead(entry, { reading.chapter_id }, true, { from_reader = true })
    end
    local record = app:isDownloaded(entry, target.id)
    if record then
        leave(app)
        app.reading = { key = reading.key, chapter_id = tostring(target.id), path = record.path }
        app.last_reading = app.reading
        app:recordHistory(entry, target.id, nil)
        ui:switchDocument(record.path, true, function(new_ui)
            Reading.configure(app, new_ui, nil)
        end)
    else
        app.pending_next = { key = reading.key, chapter = target }
        app.return_pending = true
        ui:onHome()
    end
    return true
end

function Reading.backToManga(app, ui)
    if not current(app, ui) then return false end
    app.return_pending = true
    ui:onHome()
    return true
end

function Reading.menuItems(app, ui)
    local reading, entry = current(app, ui)
    if not reading then return nil end
    local chapter = app:chapterById(entry, reading.chapter_id) or {}
    local function mode_item(mode, label)
        return { text = label, checked_func = function() return (entry.viewer or app:pref("reader_mode")) == mode end,
            callback = function()
                entry.viewer = mode; app:save(entry)
                Reading.applyMode(app, ui, entry)
                local Reader2 = dofile(HERE .. "reader.lua")
                Reader2.configure(ui, nil, Reading.readerOpts(app, mode, ui, entry))
            end }
    end
    return {
        { text = (entry.manga.title or "") .. " · " .. (chapter.title or ""), enabled = false, separator = true },
        { text = "Next chapter", callback = function() Reading.gotoChapter(app, ui, 1) end },
        { text = "Previous chapter", callback = function() Reading.gotoChapter(app, ui, -1) end },
        { text = "Back to manga page", callback = function() Reading.backToManga(app, ui) end, separator = true },
        { text_func = function() return (entry.read and entry.read[reading.chapter_id]) and "Mark chapter unread" or "Mark chapter read" end,
          callback = function()
            app:markRead(entry, { reading.chapter_id }, not (entry.read and entry.read[reading.chapter_id]))
          end },
        { text_func = function() return (entry.bookmarks and entry.bookmarks[reading.chapter_id]) and "Remove chapter bookmark" or "Bookmark chapter" end,
          callback = function()
            app:toggleBookmark(entry, { reading.chapter_id }, not (entry.bookmarks and entry.bookmarks[reading.chapter_id]))
          end, separator = true },
        { text = "Reading mode", sub_item_table = {
            mode_item("ltr", "Left to right"), mode_item("rtl", "Right to left (manga)"),
            mode_item("vertical", "Vertical"), mode_item("webtoon", "Webtoon (continuous)"),
        } },
    }
end

function Reading.onReaderReady(app, ui)
    local reading, entry = current(app, ui)
    if not reading and ui and ui.document then
        -- Opened from the file browser or resumed at startup: adopt it.
        local key, found, id, record = app:findByPath(ui.document.file)
        if key then
            app.reading = { key = key, chapter_id = tostring(id), path = record.path, adopted = true }
            reading, entry = app.reading, found
            app.last_reading = reading
        end
    end
    Reading.openDone(app)
    if not reading then return end
    UIManager:nextTick(function() reading.ready = true end)
    -- Have the next chapters ready (App:preloadNext), once this one is up.
    local okc, total = pcall(ui.document.getPageCount, ui.document)
    UIManager:scheduleIn(Reading.PRELOAD_DELAY, function()
        if app.reading ~= reading then return end
        local chapter = app:chapterById(entry, reading.chapter_id)
        if not chapter then
            logger.info("mangalibrary: preload: nothing queued, the open chapter is not in the chapter list")
            return
        end
        local ok, err = pcall(app.preloadNext, app, entry, chapter, okc and total or nil)
        if not ok then logger.warn("mangalibrary: preload", err) end
    end)
    -- After a seamless switchDocument the after_open callback does not run.
    if not ui._mangalibrary_hooked then
        Reading.applyRotation(app, ui, entry)
        local mode = Reading.applyMode(app, ui, entry)
        Reader.configure(ui, nil, Reading.readerOpts(app, mode, ui, entry))
        Reading.hook(app, ui)
    end
end

function Reading.onCloseDocument(app, ui)
    local reading, entry = current(app, ui)
    if not reading then return end
    -- Reopening the same preview with more pages: not a real close.
    if reading.reloading then return end
    if reading.stream then
        local preview = reading.path
        UIManager:scheduleIn(2, function()
            dofile(HERE .. "stream.lua").removePreview(preview)
        end)
    end
    if reading.page then app:recordHistory(entry, reading.chapter_id, reading.page) end
    -- Leaving the manga: its unfinished preloads are dropped (but for the
    -- chapter after this one), unless the reader is on the way to its next
    -- chapter.
    if not (app.pending_next and app.pending_next.key == reading.key) then
        pcall(app.cancelPreloads, app, entry, reading.chapter_id)
    end
    -- Return to the manga UI (adopted files only when the UI is the home screen).
    if not reading.adopted or app:pref("start_in_manga") then app.return_pending = true end
    -- The chapter is closed now: forget it so pending deletes can run and a
    -- later document is not mistaken for it.
    app.last_reading = reading
    if app.reading == reading then app.reading = nil end
    app:flush()
    UIManager:nextTick(function()
        app:flushPendingDeletes()
        pcall(app.pruneTemporary, app)
    end)
    -- Send the progress to SyncYomi (no-op when not set up or offline).
    UIManager:scheduleIn(3, function() app:autoSync("read") end)
end

-- Called when a FileManager comes up after the reader closed (from its
-- init, before it is shown). The manga screens must be up before the file
-- browser's first paint, or it flashes on the e-ink screen: main.lua runs
-- app.restore_now from the FileManager's Show event, in the same UI tick,
-- so the first repaint draws only the manga screen (one refresh). The
-- nextTick below is the fallback when no FileManager shows up.
function Reading.restore(app)
    if not app.return_pending then return false end
    app.return_pending = false
    local stack = app.return_stack or {}
    app.return_stack = nil
    local function open_pending()
        if not app.pending_next then return end
        local p = app.pending_next
        app.pending_next = nil
        local entry = app.library[p.key]
        if entry then app:openChapter(entry, p.chapter) end
    end
    local done = false
    local function show()
        if done then return end
        done = true
        if app.restore_now == show then app.restore_now = nil end
        if #stack == 0 then
            local reading = app.reading or app.last_reading
            local entry = reading and app.library[reading.key]
            app:showTab("library")
            if entry then app:open("manga", { entry = entry }) end
            local shown = app:top()
            if shown then shown.tap_guard_until = require("socket").gettime() + 0.8 end
        else
            app.stack = stack
            local top = app:top()
            top.tap_guard_until = require("socket").gettime() + 0.8
            app:_show(top)
        end
        -- The next chapter opens once this screen is up.
        UIManager:nextTick(open_pending)
    end
    app.restore_now = show
    UIManager:nextTick(show)
    return true
end

return Reading
