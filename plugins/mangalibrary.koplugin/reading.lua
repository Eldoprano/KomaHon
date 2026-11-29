-- Bridges the manga UI and KOReader's reader: open a chapter, remember the
-- page (history), mark read at the end, offer the next chapter like Mihon's
-- chapter transition, and come back to the manga page when the reader closes.
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Reader = dofile(HERE .. "reader.lua")

local Reading = {}

-- Called from the manga UI.
function Reading.open(app, entry, chapter, record)
    local key = app:entryKey(entry)
    app.pending_open = nil
    app.reading = { key = key, chapter_id = tostring(chapter.id), path = record.path,
        member = record.volume_member, stream = record.stream }
    app.last_reading = app.reading
    app.return_stack = app.stack
    -- Hide manga screens while reading; they are restored afterwards.
    for i = #app.stack, 1, -1 do UIManager:close(app.stack[i]) end
    app.stack = {}
    app.covers:stop()
    app:recordHistory(entry, chapter.id, entry.last_page and entry.last_page[tostring(chapter.id)])
    local ReaderUI = require("apps/reader/readerui")
    local page
    if record.volume_member then page = Reader.memberPage(record.path, record.volume_member) end
    local resume = entry.last_page and entry.last_page[tostring(chapter.id)]
    if ReaderUI.instance then
        -- Seamless switch when already reading (next chapter).
        ReaderUI.instance:switchDocument(record.path, true, function(ui)
            Reading.configure(app, ui, page or resume)
        end)
        return true
    end
    -- Seamless: no "Opening file '…'" popup. That also skips the full
    -- refresh, so ask for one once the page is configured (no ghosting
    -- from the manga screen).
    ReaderUI:showReader(record.path, nil, true, nil, function(ui)
        Reading.configure(app, ui, page or resume)
        UIManager:setDirty(nil, "full")
    end)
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

function Reading.applyMode(app, ui, entry)
    local mode = (entry and entry.viewer) or app:pref("reader_mode")
    local ok, err = pcall(function()
        if mode == "webtoon" or mode == "vertical" then
            if ui.view and ui.view.page_scroll ~= true then
                ui:handleEvent(Event:new("SetScrollMode", true))
            end
            if mode == "webtoon" then ui.zooming:onSetZoomMode("pagewidth") end
        else
            if ui.view and ui.view.page_scroll then ui:handleEvent(Event:new("SetScrollMode", false)) end
            ui.zooming:onSetZoomMode(app:pref("reader_fit") == "width" and "pagewidth" or "page")
        end
        if ui.view then ui.view.inverse_reading_order = (mode == "rtl") end
    end)
    if not ok then logger.warn("mangalibrary: reader mode", err) end
    return mode
end

-- Runs after the document opened (fresh ReaderUI).
function Reading.configure(app, ui, page)
    local _, entry = current(app, ui)
    local mode = Reading.applyMode(app, ui, entry)
    Reader.configure(ui, page, Reading.readerOpts(app, mode, ui))
    Reading.hook(app, ui)
end

function Reading.readerOpts(app, mode, ui)
    return { rtl = mode == "rtl", double_tap_zoom = app:pref("double_tap_zoom") ~= false,
        scroll = mode == "webtoon" or mode == "vertical",
        fit = (mode == "webtoon" or app:pref("reader_fit") == "width") and "pagewidth" or "page",
        on_menu = ui and function() Reading.showMenu(app, ui) end or nil }
end

local MODE_LABELS = { ltr = "Left to right", rtl = "Right to left", vertical = "Vertical", webtoon = "Webtoon" }

-- Reapply the reader configuration after a mode or fit change.
local function reconfigure(app, ui, entry)
    local mode = Reading.applyMode(app, ui, entry)
    Reader.configure(ui, nil, Reading.readerOpts(app, mode, ui))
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
    local PageBrowserWidget = require("ui/widget/pagebrowserwidget")
    local browser = PageBrowserWidget:new{ ui = ui }
    local reading = app.reading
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
        fit_label = app:pref("reader_fit") == "width" and "Fit width" or "Fit page",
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
        on_fit = function()
            app:setPref("reader_fit", app:pref("reader_fit") == "width" and "page" or "width")
            reconfigure(app, ui, entry)
        end,
        on_pages = function() Reading.showPages(app, ui) end,
        on_rotate = function() ReaderMenu.rotate() end,
        on_more = function() ui.menu:onShowMenu() end,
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
    if total and page >= total and not (entry.read and entry.read[reading.chapter_id]) and not reading.member then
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
            app.reading = { key = reading.key, chapter_id = tostring(next_chapter.id), path = record.path,
                member = record.volume_member }
            app.last_reading = app.reading
            app:recordHistory(entry, next_chapter.id, nil)
            pcall(app.downloadAhead, app, entry, next_chapter)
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
        app.reading = { key = reading.key, chapter_id = tostring(target.id), path = record.path,
            member = record.volume_member }
        app.last_reading = app.reading
        app:recordHistory(entry, target.id, nil)
        pcall(app.downloadAhead, app, entry, target)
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
                Reader2.configure(ui, nil, Reading.readerOpts(app, mode, ui))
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
            app.reading = { key = key, chapter_id = tostring(id), path = record.path, member = record.volume_member,
                adopted = true }
            reading, entry = app.reading, found
            app.last_reading = reading
        end
    end
    if not reading then return end
    UIManager:nextTick(function() reading.ready = true end)
    -- After a seamless switchDocument the after_open callback does not run.
    if not ui._mangalibrary_hooked then
        local mode = Reading.applyMode(app, ui, entry)
        Reader.configure(ui, nil, Reading.readerOpts(app, mode, ui))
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
    -- Return to the manga UI (adopted files only when the UI is the home screen).
    if not reading.adopted or app:pref("start_in_manga") then app.return_pending = true end
    -- The chapter is closed now: forget it so pending deletes can run and a
    -- later document is not mistaken for it.
    app.last_reading = reading
    if app.reading == reading then app.reading = nil end
    app:flush()
    UIManager:nextTick(function() app:flushPendingDeletes() end)
    -- Send the progress to SyncYomi (no-op when not set up or offline).
    UIManager:scheduleIn(3, function() app:autoSync("read") end)
end

-- Called when a FileManager comes up after the reader closed.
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
    if #stack == 0 then
        local reading = app.reading or app.last_reading
        local entry = reading and app.library[reading.key]
        UIManager:nextTick(function()
            app:showTab("library")
            if entry then app:open("manga", { entry = entry }) end
            local shown = app:top()
            if shown then shown.tap_guard_until = require("socket").gettime() + 0.8 end
            open_pending()
        end)
        return true
    end
    app.stack = stack
    local top = app:top()
    UIManager:nextTick(function()
        top.tap_guard_until = require("socket").gettime() + 0.8
        app:_show(top)
        open_pending()
    end)
    return true
end

return Reading
