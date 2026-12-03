-- Library tab: Mihon's main screen. Category tabs, cover grid with unread and
-- download badges, search, filter/sort/display sheet, selection mode and
-- library update.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S
local UIManager = require("ui/uimanager")

-- keep_on_push: back from the sort sheet, the download queue, settings or a
-- manga shows the grid as it was drawn when nothing changed (App:_show).
local Library = Kit.Screen:extend{ name = "mangalibrary_library", keep_on_push = true }

function Library:setup()
    self.page = 1
    self.selected = {}
    self.cat_index = self.app.settings:readSetting("library_last_category") or 1
end

-- Filtering and sorting the whole library is redone only when something
-- stored changed (App.ui_gen: a save, a setting, the queue), not for every
-- repaint (page turns, covers arriving, selection).
function Library:cached(what, compute)
    local stamp = (self.app.ui_gen or 0) .. "|" .. tostring(self.query)
    local cache = self.list_cache
    if not cache or cache.stamp ~= stamp then
        cache = { stamp = stamp }
        self.list_cache = cache
    end
    local value = cache[what]
    if value == nil then
        value = compute()
        cache[what] = value
    end
    return value
end

function Library:categoryTabs()
    return self:cached("tabs", function() return self:_categoryTabs() end)
end

function Library:_categoryTabs()
    local app = self.app
    local tabs = {}
    local counts = app:pref("show_category_counts")
    -- Counts follow the active filters and search, as in Mihon.
    local uncategorized = app:favorites("")
    if #uncategorized > 0 or #app.categories == 0 then
        tabs[#tabs + 1] = { label = "Default", key = "", count = counts and #self:filtered(uncategorized) or nil }
    end
    for _, name in ipairs(app.categories) do
        tabs[#tabs + 1] = { label = name, key = name, count = counts and #self:filtered(app:favorites(name)) or nil }
    end
    return tabs
end

local function latest_upload(entry)
    local best = 0
    for _, c in ipairs(entry.chapters or {}) do best = math.max(best, tonumber(c.date_upload) or 0) end
    return best
end

function Library:filtered(list)
    local app = self.app
    local filter = app:pref("library_filter") or {}
    local query = self.query and self.query:lower()
    local out = {}
    for _, entry in ipairs(list) do
        local ok = true
        if query and not ((entry.manga.title or ""):lower():find(query, 1, true)
            or (entry.manga.author or ""):lower():find(query, 1, true)) then ok = false end
        -- true: only manga that have it; false: only manga that do not.
        local function test(key, has)
            local want = filter[key]
            if want == nil then return true end
            return (want == true) == (has() and true or false)
        end
        if ok and app:pref("downloaded_only") and app:downloadedCount(entry) == 0 then ok = false end
        ok = ok and test("downloaded", function() return app:downloadedCount(entry) > 0 end)
            and test("unread", function() return app:unreadCount(entry) > 0 end)
            and test("started", function() return app:readCount(entry) > 0 or entry.history ~= nil end)
            and test("bookmarked", function() return entry.bookmarks and next(entry.bookmarks) end)
            and test("completed", function() return entry.manga.status == "completed" end)
        if ok then out[#out + 1] = entry end
    end
    return out
end

function Library:entries(category)
    return self:cached("entries:" .. tostring(category), function() return self:_entries(category) end)
end

function Library:_entries(category)
    local app = self.app
    local out = self:filtered(app:favorites(category))
    local sort, desc = app:pref("library_sort"), app:pref("library_sort_desc")
    local function title(e) return (e.manga.title or ""):lower() end
    local keyfn = ({
        alpha = title,
        total = function(e) return #(e.chapters or {}) end,
        last_read = function(e) return e.history and e.history.time or 0 end,
        last_update = function(e) return e.last_update or 0 end,
        unread = function(e) return app:unreadCount(e) end,
        latest = latest_upload,
        added = function(e) return e.date_added or 0 end,
    })[sort] or title
    -- One key per manga, not one per comparison (the unread and latest
    -- keys walk the chapter list).
    local keys, titles = {}, {}
    for _, e in ipairs(out) do keys[e], titles[e] = keyfn(e), title(e) end
    table.sort(out, function(a, b)
        local ka, kb = keys[a], keys[b]
        if ka == kb then return titles[a] < titles[b] end
        if desc then return ka > kb end
        return ka < kb
    end)
    return out
end

function Library:build()
    local app, m = self.app, self.m
    local y = 0
    local nsel = 0
    for _ in pairs(self.selected) do nsel = nsel + 1 end
    if nsel > 0 then
        y = self:topBar{ title = nsel .. " selected", selection = true, close_icon = true,
            back = function() self.selected = {}; self:refresh() end,
            actions = {
                { icon = "label", cb = function() self:changeCategories() end },
                { icon = "done_all", cb = function() self:markSelected(true) end },
                { icon = "download", cb = function() self:downloadSelected() end },
                { icon = "delete", cb = function() self:removeSelected() end },
                { icon = "menu", cb = function() self:selectionMenu() end },
            } }
    else
        y = self:topBar{ title = self.query and ('"' .. self.query .. '"') or "Library",
            subtitle = app.update_status or (not app:queueStatus() and self:keptText() or nil),
            back = self.query and function() self.query = nil; self.page = 1; self:refresh() end or nil,
            actions = {
                { icon = "search", cb = function() self:search() end },
                { icon = "filter", cb = function() self:displayOptions() end },
                { icon = "refresh", cb = function() self:updateLibrary() end, hold = function() app:cancelUpdate() end },
                { icon = "menu", cb = function() self:overflow() end },
            } }
    end
    local tabs = app:pref("show_category_tabs") and self:categoryTabs() or {}
    local category
    if #tabs > 1 or (#tabs == 1 and #app.categories > 0) then
        self.cat_index = math.max(1, math.min(self.cat_index, #tabs))
        y = y + self:tabStrip(tabs, self.cat_index, y, function(i)
            self.cat_index, self.page = i, 1
            app.settings:saveSetting("library_last_category", i)
            self:refresh()
        end)
        category = tabs[self.cat_index].key
    end
    self.category = category
    local nav_y = m.h - m.nav_h
    local pager_h = m.pager_h
    local area_h = nav_y - y - pager_h
    local entries = self:entries(category)
    self.current = entries
    if #entries == 0 then
        local msg = self.query and "No matches in your library." or
            (next(app:pref("library_filter") or {}) and "No manga match the active filters." or
            "Your library is empty.\nBrowse sources and tap the heart to add manga.")
        self:centerMessage(msg, y, area_h, { icon = "library",
            button = not self.query and "Browse sources" or nil,
            cb = function() app:showTab("browse") end })
    elseif app:pref("library_display") == "list" then
        self:buildList(entries, y, area_h)
    else
        self:buildGrid(entries, y, area_h)
    end
    self:pager(self.page, self.total_pages or 1, nav_y - pager_h, function(p) self:goPage(p) end)
    self:bottomNav("library", function(id) app:showTab(id) end, { updates = app:updatesBadge() })
end

-- The number of the chapter the reader is on: the one in progress, else the
-- next unread. Nothing when it has no number or everything is read.
function Library:chapterText(entry)
    local chapter = self.app:nextToRead(entry)
    local n = chapter and tonumber(chapter.number)
    if not n or n < 0 then return nil end
    return string.format("%g", n)
end

function Library:itemFor(entry)
    local app = self.app
    local item = app:coverItem(entry, { title = entry.manga.title, entry = entry,
        cover_path = app:coverPath(entry),
        chapter = app:pref("show_chapter_badge") and self:chapterText(entry) or nil,
        unread = app:pref("show_unread_badge") and app:unreadCount(entry) or nil,
        downloaded = app:pref("show_download_badge") and app:downloadedCount(entry) or nil,
        lang = app:pref("show_lang_badge") and app.sources[entry.source] and app.sources[entry.source].lang or nil,
        selected = self.selected[entry._key] })
    return item
end

function Library:buildGrid(entries, y, area_h)
    local app, m = self.app, self.m
    local cols = app:pref("library_columns")
    local g = Kit.coverGrid(m.w, area_h, cols ~= 0 and cols or nil, m.pad, m.gap)
    self.total_pages = math.max(1, math.ceil(#entries / g.per_page))
    self.page = math.max(1, math.min(self.page, self.total_pages))
    local first = (self.page - 1) * g.per_page + 1
    local visible = {}
    for i = first, math.min(#entries, first + g.per_page - 1) do
        local slot = i - first
        local col, row = slot % g.columns, math.floor(slot / g.columns)
        local x = m.pad + col * (g.card_w + m.gap)
        local cy = y + m.pad + row * (g.card_h + m.gap)
        local item = self:itemFor(entries[i])
        visible[#visible + 1] = item
        local can_continue = app:pref("show_continue_button") and next(self.selected) == nil
            and app:nextToRead(entries[i]) ~= nil
        self:coverCard(item, x, cy, g, {
            on_tap = function(it) self:tapEntry(it.entry, { x = x, y = cy, w = g.card_w, h = g.cover_h }) end,
            on_hold = function(it) self:toggleSelect(it.entry) end,
            on_continue = can_continue and function(it) self:continueReading(it.entry) end or nil,
        })
    end
    self.visible = visible
    self:coversForVisible()
end

-- Open the chapter Mihon's Resume button would open, straight from the cover.
function Library:continueReading(entry)
    local chapter = self.app:nextToRead(entry)
    if chapter then self.app:openChapter(entry, chapter) end
end

function Library:buildList(entries, y, area_h)
    local app, m = self.app, self.m
    local row_h = S(72)
    local per = math.max(1, math.floor((area_h - m.pad) / row_h))
    self.total_pages = math.max(1, math.ceil(#entries / per))
    self.page = math.max(1, math.min(self.page, self.total_pages))
    local first = (self.page - 1) * per + 1
    local visible = {}
    for i = first, math.min(#entries, first + per - 1) do
        local ry = y + (i - first) * row_h
        local item = self:itemFor(entries[i])
        visible[#visible + 1] = item
        local thumb_w = math.floor((row_h - S(10)) / 1.4)
        self:rect(m.pad, ry + S(5), thumb_w, row_h - S(10), Kit.FAINT)
        self:image(item.cover_path, m.pad, ry + S(5), thumb_w, row_h - S(10))
        local tx = m.pad * 2 + thumb_w
        self:text(item.title, tx, ry + S(10), m.w - tx - S(90), { size = 15, bold = true })
        local sub = app:sourceName(entries[i].source)
        self:text(sub, tx, ry + S(38), m.w - tx - S(90), { size = 12, color = Kit.DARK })
        local bx = m.w - m.pad
        if item.chapter then
            local w = self:measure(item.chapter, 11, true) + S(8)
            bx = bx - w
            self:badge(item.chapter, bx, ry + S(24), true)
            bx = bx - S(4)
        end
        if item.downloaded and item.downloaded > 0 then
            local w = self:measure(tostring(item.downloaded), 11, true) + S(8)
            bx = bx - w
            self:badge(tostring(item.downloaded), bx, ry + S(24), false)
        end
        if item.unread and item.unread > 0 then
            local w = self:measure(tostring(item.unread), 11, true) + S(8)
            bx = bx - w - S(4)
            self:badge(tostring(item.unread), bx, ry + S(24), true)
        end
        if item.selected then self:rect(0, ry, S(6), row_h, Kit.BLACK) end
        self:rect(tx, ry + row_h - 1, m.w - tx, 1, Kit.LIGHT)
        self:hit(0, ry, m.w, row_h, function() self:tapEntry(item.entry, { x = 0, y = ry, w = m.w, h = row_h }) end,
            function() self:toggleSelect(item.entry) end)
    end
    self.visible = visible
    self:coversForVisible()
end

-- A filter, sort, search or category change shows other manga: fetch the
-- covers those need (a repaint with the same manga changes nothing).
function Library:coversForVisible()
    local ids = {}
    for i, item in ipairs(self.visible or {}) do ids[i] = tostring(item.cover_url or item.cover_alt or i) end
    local sig = table.concat(ids, "\n")
    if sig == self.covers_sig then return end
    self.covers_sig = sig
    UIManager:nextTick(function()
        if not self.closed and self.visible then self.app.covers:start(self.visible) end
    end)
end

function Library:onShown()
    if self.visible then self.app.covers:start(self.visible) end
    self.app:autoUpdateLibrary()
end
-- Under the title: how many manga the library update covers.
function Library:keptText()
    if self.query then return nil end
    local n = self.app:keptUpdatedCount()
    return n == 0 and "None kept updated" or (n .. " kept updated")
end
function Library:onCoversUpdated() self:refresh() end
function Library:onAppChanged(reason)
    if reason == "queue" or Kit.quietChange(reason) then return end -- badges refresh on next build
    self:refresh()
end

function Library:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
    self.app.covers:start(self.visible or {})
end

-- Opening a manga takes a moment on an e-reader (its chapter list is read
-- and laid out), so the cover answers the tap at once. A second, impatient
-- tap arrives when the manga page is up: that page ignores taps for a moment,
-- so it opens nothing there.
Library.OPEN_GUARD = 0.4
function Library:tapEntry(entry, area)
    if next(self.selected) then return self:toggleSelect(entry) end
    if self.opening then return end
    self.opening = true
    local mark = area and self:pressed(area.x, area.y, area.w, area.h)
    local ok, screen = pcall(self.app.open, self.app, "manga", { entry = entry })
    self.opening = nil
    if mark then self:released(mark) end
    if not ok then error(screen, 0) end
    screen.tap_guard_until = require("socket").gettime() + Library.OPEN_GUARD
end

function Library:toggleSelect(entry)
    local key = entry._key
    self.selected[key] = not self.selected[key] or nil
    self:refresh()
end

function Library:selectedEntries()
    local list = {}
    for key in pairs(self.selected) do
        if self.app.library[key] then list[#list + 1] = self.app.library[key] end
    end
    return list
end

function Library:markSelected(value)
    for _, entry in ipairs(self:selectedEntries()) do
        local ids = {}
        for _, c in ipairs(entry.chapters or {}) do ids[#ids + 1] = c.id end
        self.app:markRead(entry, ids, value)
    end
    self.selected = {}
    self:refresh()
end

function Library:downloadSelected()
    local app = self.app
    app:menu("Download", {
        { text = "Next unread chapter", callback = function() self:queueUnread(1) end },
        { text = "Next 5 unread", callback = function() self:queueUnread(5) end },
        { text = "Next 10 unread", callback = function() self:queueUnread(10) end },
        { text = "All unread", callback = function() self:queueUnread(math.huge) end },
    })
end
function Library:queueUnread(n)
    local app = self.app
    for _, entry in ipairs(self:selectedEntries()) do
        local list = {}
        for _, c in ipairs(app.sortChapters(entry.chapters or {}, false)) do
            if #list >= n then break end
            if not (entry.read and entry.read[tostring(c.id)]) and not app:isKept(entry, c.id) then
                list[#list + 1] = c
            end
        end
        app:downloadChapters(entry, list)
    end
    self.selected = {}
    self:refresh()
end

function Library:removeSelected()
    local entries = self:selectedEntries()
    if #entries == 0 then return end
    self.app:askRemoveFromLibrary(entries, function()
        self.selected = {}
        self:refresh()
    end)
end

-- "Delete downloads" of the selected manga, after saying how many and how
-- much space that frees.
function Library:deleteSelectedDownloads()
    local app = self.app
    local entries = self:selectedEntries()
    local bytes, count, with, seen = 0, 0, 0, {}
    for _, entry in ipairs(entries) do
        local b, n = app:downloadUsage(entry, seen)
        bytes, count = bytes + b, count + n
        if n > 0 then with = with + 1 end
    end
    if count == 0 then return app:toast("No downloaded chapters in the selection") end
    local Storage = dofile(app.HERE .. "storage.lua")
    app:confirm("Delete " .. count .. " downloaded chapter" .. (count == 1 and "" or "s") .. " of " .. with ..
        " manga?\nThis frees " .. Storage.size(bytes) .. ". The manga stay in the library.", "Delete", function()
        local deleted = 0
        for _, entry in ipairs(entries) do deleted = deleted + app:deleteAllDownloads(entry) end
        app:toast(deleted .. " downloaded chapter" .. (deleted == 1 and "" or "s") .. " deleted")
        self.selected = {}
        self:refresh()
    end)
end

function Library:changeCategories()
    local entries = self:selectedEntries()
    self.app:open("categories", { assign = entries, on_done = function() self.selected = {} end })
end

function Library:selectionMenu()
    local app = self.app
    app:menu("Selection", {
        { text = "Select all in this category", callback = function()
            for _, entry in ipairs(self.current or {}) do self.selected[entry._key] = true end
            self:refresh()
        end },
        { text = "Invert selection", callback = function()
            for _, entry in ipairs(self.current or {}) do
                self.selected[entry._key] = not self.selected[entry._key] or nil
            end
            self:refresh()
        end },
        { text = "Mark as unread", callback = function() self:markSelected(false) end },
        { text = "Delete downloads", callback = function() self:deleteSelectedDownloads() end },
    })
end

-- Filter, sort and display sheet (also a second tap on the Library tab).
function Library:displayOptions()
    self.app:open("options", { kind = "library_display", on_change = function() self.page = 1 end })
end
Library.onTabReselect = Library.displayOptions

function Library:search()
    self.app:input("Search library", self.query or "", function(text)
        text = text:match("^%s*(.-)%s*$")
        self.query = text ~= "" and text or nil
        self.page = 1
        self:refresh()
    end, { hint = "Title or author" })
end

function Library:updateLibrary()
    local app = self.app
    if app.update_job then
        return app:confirm("A library update is running.\n" .. (app.update_status or ""), "Stop", function() app:cancelUpdate() end)
    end
    app:updateLibrary(self.category ~= nil and self.category ~= "" and self.category or nil)
    self:refresh()
end

function Library:overflow()
    local app = self.app
    app:menu("Library", {
        { text = "Update library", callback = function() app:updateLibrary() end },
        { text = "Update this category", enabled = self.category ~= nil, callback = function()
            app:updateLibrary(self.category ~= "" and self.category or "") end },
        { text = "Open random manga", callback = function()
            local list = self.current or {}
            if #list > 0 then app:open("manga", { entry = list[math.random(#list)] }) end
        end },
        { text = "Edit categories", callback = function() app:open("categories") end },
        { text = "Download queue", callback = function() app:open("downloads") end },
        { text = "Settings", callback = function() app:open("options", { kind = "settings" }) end },
    })
end

return Library
