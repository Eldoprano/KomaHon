-- Bridges the manga UI and KOReader's reader: open a chapter, remember the
-- page (history), mark read at the end, offer the next chapter like Mihon's
-- chapter transition, and come back to the manga page when the reader closes.
local ButtonDialog = require("ui/widget/buttondialog")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Reader = dofile(HERE .. "reader.lua")

local Reading = {}

-- Called from the manga UI.
function Reading.open(app, entry, chapter, record)
    local key = app:entryKey(entry)
    app.reading = { key = key, chapter_id = tostring(chapter.id), path = record.path,
        member = record.volume_member }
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
        ReaderUI.instance:switchDocument(record.path, true)
        return true
    end
    ReaderUI:showReader(record.path, nil, nil, nil, function(ui)
        Reading.configure(app, ui, page or resume)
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
    Reader.configure(ui, page, { rtl = mode == "rtl", double_tap_zoom = app:pref("double_tap_zoom"),
        scroll = mode == "webtoon" or mode == "vertical" })
    Reading.hook(app, ui)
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
    reading.page = page
    -- Throttle writes: history is saved when the page settles or on close.
    if reading.save_scheduled then return end
    reading.save_scheduled = true
    UIManager:scheduleIn(3, function()
        reading.save_scheduled = false
        if app.reading == reading then app:recordHistory(entry, reading.chapter_id, reading.page) end
    end)
    local total = ui.document.info and ui.document.info.number_of_pages
    if total and page >= total and not (entry.read and entry.read[reading.chapter_id]) and not reading.member then
        -- Reaching the last page counts as read (Mihon does the same).
        app:markRead(entry, { reading.chapter_id }, true)
    end
end

function Reading.endOfChapter(app, ui)
    local reading, entry = current(app, ui)
    if not reading then return end
    if not (entry.read and entry.read[reading.chapter_id]) then
        app:markRead(entry, { reading.chapter_id }, true)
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
            app:recordHistory(entry, next_chapter.id, nil)
            ui:switchDocument(record.path, true)
        else
            app.return_to = "chapter"
            app.pending_next = { key = reading.key, chapter = next_chapter }
            ui:onClose()
        end
    end
    if next_chapter and policy == "always" then
        UIManager:nextTick(open_next)
        return true
    end
    local dialog
    local downloaded = next_chapter and app:isDownloaded(entry, next_chapter.id)
    local text = "Finished: " .. (chapter.title or "chapter")
    if next_chapter then
        text = text .. "\nNext: " .. (next_chapter.title or "chapter") .. (downloaded and "" or "  (not downloaded)")
    else
        text = text .. "\nThere is no next chapter."
    end
    local buttons = {}
    if next_chapter then
        buttons[#buttons + 1] = {{ text = downloaded and "Read next chapter" or "Download and read next",
            callback = function() UIManager:close(dialog); open_next() end }}
    end
    buttons[#buttons + 1] = {{ text = "Back to manga", callback = function()
        UIManager:close(dialog)
        ui:onClose()
    end }}
    buttons[#buttons + 1] = {{ text = "Stay on this page", callback = function() UIManager:close(dialog) end }}
    dialog = ButtonDialog:new{ title = text, buttons = buttons, name = "end_document" }
    UIManager:show(dialog)
    return true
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
        end
    end
    if not reading then return end
    -- After a seamless switchDocument the after_open callback does not run.
    if not ui._mangalibrary_hooked then
        local mode = Reading.applyMode(app, ui, entry)
        Reader.configure(ui, nil, { rtl = mode == "rtl", double_tap_zoom = app:pref("double_tap_zoom"),
            scroll = mode == "webtoon" or mode == "vertical" })
        Reading.hook(app, ui)
    end
end

function Reading.onCloseDocument(app, ui)
    local reading, entry = current(app, ui)
    if not reading then return end
    if reading.page then app:recordHistory(entry, reading.chapter_id, reading.page) end
    -- Return to the manga UI (adopted files only when the UI is the home screen).
    if not reading.adopted or app:pref("start_in_manga") then app.return_pending = true end
end

-- Called when a FileManager comes up after the reader closed.
function Reading.restore(app)
    if not app.return_pending then return false end
    app.return_pending = false
    local stack = app.return_stack or {}
    app.return_stack = nil
    if #stack == 0 then
        local reading = app.reading
        local entry = reading and app.library[reading.key]
        UIManager:nextTick(function()
            app:showTab("library")
            if entry then app:open("manga", { entry = entry }) end
        end)
        return true
    end
    app.stack = stack
    local top = app:top()
    UIManager:nextTick(function()
        app:_show(top)
        if app.pending_next then
            local p = app.pending_next
            app.pending_next = nil
            local entry = app.library[p.key]
            if entry then app:openChapter(entry, p.chapter) end
        end
    end)
    return true
end

return Reading
