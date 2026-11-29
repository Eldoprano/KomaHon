local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local ConfirmBox = require("ui/widget/confirmbox")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local Device = require("device")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local HTTP = dofile(HERE .. "http.lua")
local Download = dofile(HERE .. "download.lua")
local AniList = dofile(HERE .. "anilist.lua")
local Grid = dofile(HERE .. "grid.lua")
local CoverCache = dofile(HERE .. "covercache.lua")
local Queue = dofile(HERE .. "queue.lua")
local LibraryFile = dofile(HERE .. "libraryfile.lua")
local TokenFile = dofile(HERE .. "tokenfile.lua")
local Reader = dofile(HERE .. "reader.lua")
local Access = dofile(HERE .. "koreaderaccess.lua")

local Manga = WidgetContainer:extend{ name = "mangalibrary", is_doc_only = false }

function Manga:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/mangalibrary.lua")
    self.library = self.settings:readSetting("library") or {}
    self.categories = self.settings:readSetting("categories") or {}
    self.sources = {}
    self.source_errors = {}
    -- Source files are locally installed trusted Lua code, never fetched or
    -- executed from a catalogue. APK files cannot be loaded by this runtime.
    for file in lfs.dir(HERE .. "sources") do
        if file:match("%.lua$") then
            local ok, source = pcall(dofile, HERE .. "sources/" .. file)
            if ok and type(source) == "table" and source.id and source.name
                and type(source.search) == "function" and type(source.chapters) == "function"
                and type(source.pages) == "function" then
                self.sources[source.id] = source
            else self.source_errors[#self.source_errors + 1] = file end
        end
    end
    self.http = HTTP.new(function(fn)
        -- Only each bounded HTTP operation forks; the parent saves download
        -- checkpoints and stays responsive between pages.
        local completed, ok, value = Trapper:dismissableRunInSubprocess(function()
            local success, result = pcall(fn)
            return success, result
        end, "Connecting… Tap to cancel.")
        if not completed then error("Cancelled; completed pages are saved", 0) end
        if not ok then error(tostring(value), 0) end
        return value
    end)
    self.cover_cache = CoverCache.new(DataStorage:getDataDir() .. "/cache/mangalibrary-covers", function()
        if self.active_grid then self.active_grid:refresh() end
    end)
    self.queue = Queue.new{
        settings = self.settings, library = self.library, sources = self.sources,
        root = function() return self.settings:readSetting("download_dir") or "/mnt/onboard/Manga" end,
        on_change = function()
            if self.active_grid and self.active_tab == "Downloads" then
                self:refreshDownloads()
            end
        end,
    }
    self.queue:start()
    self.ui.menu:registerToMainMenu(self)
    if os.getenv("MANGA_LIBRARY_START") == "1" then
        UIManager:nextTick(function() self:home() end)
    end
end

function Manga:save()
    self.settings:saveSetting("library", self.library)
    self.settings:saveSetting("categories", self.categories)
    self.settings:flush()
end
function Manga:message(text) UIManager:show(InfoMessage:new{ text = text }) end
function Manga:input(title, value, callback, password)
    local dialog
    dialog = InputDialog:new{
        title = title, input = value or "", text_type = password and "password" or nil,
        buttons = {{
            { text = "Cancel", callback = function() UIManager:close(dialog) end },
            { text = "OK", callback = function()
                local result = dialog:getInputText()
                UIManager:close(dialog)
                callback(result)
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end
function Manga:menu(title, items)
    local menu
    local rows = {}
    for _, item in ipairs(items) do
        local action = item.callback
        rows[#rows + 1] = { text = item.text, enabled = item.enabled, callback = function()
            UIManager:close(menu)
            if action then action() end
        end }
    end
    menu = Menu:new{ title = title, item_table = rows, width = Device.screen:getWidth(),
        height = Device.screen:getHeight(), is_borderless = true, is_popout = false }
    UIManager:show(menu)
end
function Manga:online(work)
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local ok, err = pcall(work)
            Trapper:reset()
            if not ok then self:message(tostring(err)) end
        end)
    end)
end
function Manga:addToMainMenu(items)
    items.mangalibrary = { text = "Manga Library", sorting_hint = "search",
        callback = function() self:home() end }
end
function Manga:showGrid(title, items, tab, options)
    options = options or {}
    if self.active_grid then UIManager:close(self.active_grid) end
    self.cover_cache:stop()
    local grid
    grid = Grid:new{
        title = title, items = items, tab = tab,
        layout_mode = options.layout_mode,
        header_action = options.header_action or (tab == "Library" and "Menu" or nil),
        has_next = options.has_next, empty_text = options.empty_text,
        on_more = options.on_more,
        on_header = options.on_header or function() self:headerMenu() end,
        on_back = function()
            if tab == "Library" then self:returnToKobo() else self:showLibrary() end
        end,
        on_select = options.on_select,
        on_tab = function(name) self:openTab(name) end,
        on_visible = function(visible) self.cover_cache:start(visible) end,
        on_close = function()
            if self.active_grid == grid then
                self.active_grid = nil
                self.cover_cache:stop()
            end
        end,
    }
    self.active_grid, self.active_tab = grid, tab
    UIManager:show(grid)
    self.cover_cache:start(grid:visibleItems())
end
function Manga:openTab(name)
    if name == "Library" then self:showLibrary()
    elseif name == "Browse" then self:homeSources()
    elseif name == "Downloads" then self:showDownloads()
    elseif name == "Categories" then self:showCategories() end
end
function Manga:headerMenu()
    local ssh_status = Access.sshStatus(self.ui)
    self:menu("Manga Library", {
        { text = "Browse manga", callback = function() self:homeSources() end },
        { text = "Search library", callback = function()
            self:input("Find in library", "", function(query) self:showLibrary(nil, query) end)
        end },
        { text = "Settings", callback = function() self:configure() end },
        { text = "KOReader settings", callback = function()
            local ok, err = Access.openSettings(self.ui)
            if not ok then self:message(err) end
        end },
        { text = ssh_status and ("SSH server: " .. (ssh_status.running and "On" or "Off"))
            or "SSH server unavailable", callback = function()
            local key_path = DataStorage:getFullDataDir() .. "/settings/SSH/authorized_keys"
            local ok, err = Access.toggleSSH(self.ui, key_path)
            if not ok then self:message(err) end
        end },
        { text = "Return to Kobo", callback = function() self:returnToKobo() end },
    })
end
function Manga:home() self:showLibrary() end
function Manga:homeSources()
    local items = {}
    local ids = {}
    for id in pairs(self.sources) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local source = self.sources[id]
        items[#items + 1] = { text = "Search " .. source.name, callback = function()
            self:input("Search " .. source.name .. " (blank: popular)", "", function(query)
                self:browse(source, query, 1)
            end)
        end }
    end
    if #self.source_errors > 0 then
        items[#items + 1] = { text = "Source load errors", callback = function()
            self:message("Could not load: " .. table.concat(self.source_errors, ", "))
        end }
    end
    self:menu("Browse sources", items)
end
function Manga:browse(source, query, page)
    self:online(function()
        local results = source:search(self.http, query, page)
        if #results.items == 0 then return self:message("No manga found.") end
        for _, manga in ipairs(results.items) do manga.subtitle = source.name end
        self:showGrid(source.name .. " · " .. (query == "" and "Popular" or query),
            results.items, "Browse", {
                has_next = results.has_next,
                on_more = function() self:browse(source, query, page + 1) end,
                on_header = function() self:homeSources() end,
                on_select = function(manga) self:showManga(source, manga) end,
            })
    end)
end
function Manga:entry(source, manga)
    local key = source.id .. ":" .. tostring(manga.id)
    if not self.library[key] then
        self.library[key] = { source = source.id, manga = manga, downloads = {} }
    end
    return self.library[key]
end
function Manga:showLibrary(category, query)
    local entries = {}
    for _, entry in pairs(self.library) do
        local include = true
        if category then
            include = false
            for _, name in ipairs(entry.categories or {}) do
                if name == category then include = true; break end
            end
        end
        if query and not entry.manga.title:lower():find(query:lower(), 1, true) then include = false end
        if include then entries[#entries + 1] = entry end
    end
    table.sort(entries, function(a, b) return a.manga.title < b.manga.title end)
    local items = {}
    for _, entry in ipairs(entries) do
        local downloaded = 0
        for _, row in pairs(entry.downloads or {}) do
            if row.path and lfs.attributes(row.path, "mode") == "file" then downloaded = downloaded + 1 end
        end
        items[#items + 1] = { title = entry.manga.title, cover_url = entry.manga.cover_url,
            status = downloaded .. " chapters saved", entry = entry }
    end
    self:showGrid(category or (query and "Library search" or "Library"), items,
        category and "Categories" or "Library", {
            empty_text = category and "No manga in this category." or "Browse a source to add manga.",
            on_select = function(item)
                local entry = item.entry
                self:showManga(self.sources[entry.source] or {id = entry.source}, entry.manga)
            end,
            on_header = function()
                if category then self:categoryActions(category) else self:headerMenu() end
            end,
        })
end
function Manga:downloadItems()
    local items = {}
    for _, job in ipairs(self.queue:list()) do
        local is_volume = job.kind == "volume"
        local members = job.members or {}
        local first = members[1] and members[1].title
        local last = members[#members] and members[#members].title
        local title = is_volume and (first and ("Volume: " .. first ..
            (first ~= last and "–" .. last or "")) or "Volume")
            or (job.chapter and job.chapter.title or "Chapter")
        local manga_title = job.manga and job.manga.title or "Manga"
        local progress = job.status
        if (job.status == "downloading" or job.status == "building")
            and job.total and job.total > 0 then
            progress = string.format("%s %d/%d", is_volume and "Building" or "Downloading",
                job.done or 0, job.total)
        elseif job.status == "failed" then
            progress = "Failed · tap for reason"
        elseif job.status == "queued" then
            progress = job.message or "Waiting"
        elseif job.status == "done" then
            progress = "Saved"
        end
        items[#items + 1] = { title = title, subtitle = manga_title,
            status = progress, job = job }
    end
    return items
end
function Manga:refreshDownloads()
    if not self.active_grid or self.active_tab ~= "Downloads" then return end
    self.active_grid:refresh(self:downloadItems())
end
function Manga:showDownloads()
    self:showGrid("Downloads", self:downloadItems(), "Downloads", {
        layout_mode = "list",
        header_action = "Clear",
        on_header = function()
            local removed = self.queue:clearFinished()
            if removed == 0 then self:message("No completed or cancelled downloads to clear.")
            else self:message(removed .. " completed/cancelled item(s) cleared from this list. Manga files remain saved.") end
        end,
        empty_text = "No downloads queued. Choose chapters from Browse or Library.",
        on_select = function(item)
            local job = item.job
            if job.status == "failed" then
                UIManager:show(ConfirmBox:new{
                    text = item.title .. "\n\n" .. tostring(job.error or job.message or "Download failed without a saved reason."),
                    ok_text = job.kind == "volume" and "Retry volume" or "Retry download",
                    cancel_text = "Close",
                    ok_callback = function() self.queue:retry(job.id) end,
                })
                return
            end
            local choices = {
                { text = item.title .. " · " .. item.subtitle,
                    callback = function() self:message(job.message or job.status) end },
            }
            if job.status == "queued" or job.status == "downloading" or job.status == "building" then
                choices[#choices + 1] = { text = job.kind == "volume" and "Cancel volume" or "Cancel download", callback = function()
                    self.queue:cancel(job.id)
                end }
            elseif job.status == "cancelled" then
                choices[#choices + 1] = { text = "Retry download", callback = function()
                    self.queue:retry(job.id)
                end }
            elseif job.status == "done" then
                choices[#choices + 1] = { text = "Saved on SD card", callback = function()
                    self:message(job.path or "Downloaded")
                end }
            end
            self:menu("Download", choices)
        end,
    })
end
function Manga:showCategories()
    local items = { { title = "+ New category", is_new = true } }
    for _, name in ipairs(self.categories) do
        local count = 0
        for _, entry in pairs(self.library) do
            for _, membership in ipairs(entry.categories or {}) do
                if membership == name then count = count + 1; break end
            end
        end
        items[#items + 1] = { title = name, status = count .. " manga", category = name }
    end
    self:showGrid("Categories", items, "Categories", {
        on_select = function(item)
            if item.is_new then self:newCategory()
            else self:showLibrary(item.category) end
        end,
    })
end
function Manga:newCategory(on_create)
    self:input("New category name", "", function(value)
        local name = value:match("^%s*(.-)%s*$")
        if name == "" or #name > 48 then return self:message("Use a category name up to 48 characters.") end
        for _, current in ipairs(self.categories) do
            if current:lower() == name:lower() then return self:message("That category already exists.") end
        end
        self.categories[#self.categories + 1] = name
        table.sort(self.categories)
        self:save()
        if on_create then on_create(name) else self:showCategories() end
    end)
end
function Manga:categoryActions(name)
    self:menu(name, {
        { text = "Show manga", callback = function() self:showLibrary(name) end },
        { text = "Remove category", callback = function()
            UIManager:show(ConfirmBox:new{
                text = "Remove category '" .. name .. "'? Manga and downloads will stay in your library.",
                ok_text = "Remove", ok_callback = function()
                    for i, current in ipairs(self.categories) do
                        if current == name then table.remove(self.categories, i); break end
                    end
                    for _, entry in pairs(self.library) do
                        for i = #(entry.categories or {}), 1, -1 do
                            if entry.categories[i] == name then table.remove(entry.categories, i) end
                        end
                    end
                    self:save()
                    self:showCategories()
                end,
            })
        end },
    })
end
function Manga:assignCategory(entry)
    local items = { { text = "+ New category", callback = function()
        self:newCategory(function(name)
            entry.categories = entry.categories or {}
            entry.categories[#entry.categories + 1] = name
            self:save()
            self:assignCategory(entry)
        end)
    end } }
    for _, name in ipairs(self.categories) do
        local has = false
        for _, current in ipairs(entry.categories or {}) do
            if current == name then has = true; break end
        end
        items[#items + 1] = { text = (has and "[x] " or "[ ] ") .. name, callback = function()
            entry.categories = entry.categories or {}
            if has then
                for i = #entry.categories, 1, -1 do
                    if entry.categories[i] == name then table.remove(entry.categories, i) end
                end
            else entry.categories[#entry.categories + 1] = name end
            self:save()
            self:assignCategory(entry)
        end }
    end
    self:menu("Categories · " .. entry.manga.title, items)
end
function Manga:returnToKobo()
    local function quit()
        self.cover_cache:stop()
        self.queue:stop()
        UIManager:quit()
    end
    if self.queue:hasPending() then
        UIManager:show(ConfirmBox:new{
            text = "Downloads are still running. Return to Kobo and resume them next time?",
            ok_text = "Return to Kobo", ok_callback = quit,
        })
    else quit() end
end
local function ordered_chapters(chapters)
    local result = {}
    for index, chapter in ipairs(chapters) do result[#result + 1] = { chapter = chapter, index = index } end
    table.sort(result, function(a, b)
        local an, bn = tonumber(a.chapter.number), tonumber(b.chapter.number)
        if an and bn and an ~= bn then return an < bn end
        if an and not bn then return true end
        if bn and not an then return false end
        return a.index > b.index
    end)
    local ordered = {}
    for _, row in ipairs(result) do ordered[#ordered + 1] = row.chapter end
    return ordered
end
function Manga:refreshReadStatus(entry)
    entry.read = entry.read or {}
    for id, record in pairs(entry.downloads or {}) do
        local manual = entry.read_manual and entry.read_manual[id]
        if manual ~= nil then entry.read[id] = manual
        elseif record.path then
            local status = LibraryFile.nickelStatus(record.path)
            if status and status.indexed and status.read_status == 2 then entry.read[id] = true end
        end
    end
    self:save()
end
function Manga:showManga(source, manga)
    local entry = self:entry(source, manga)
    -- Search results may carry a cover that an older saved entry did not have.
    if manga.cover_url and not entry.manga.cover_url then entry.manga.cover_url = manga.cover_url end
    local items = {
        { text = "Save to library", callback = function() self:save(); self:message("Saved to library.") end },
        { text = "Chapters", callback = function() self:showChapters(source, manga) end },
        { text = "Download next 5 not downloaded", callback = function()
            self:online(function()
                self:refreshReadStatus(entry)
                local chapters = ordered_chapters(source:chapters(self.http, manga))
                local selected, has_read = self.queue:enqueueNextUnread(source, manga, chapters, entry, 5)
                if #selected == 0 then return self:message("No eligible chapters to queue.") end
                self:message(#selected .. " chapter(s) queued from the oldest available. " ..
                    (has_read and "Read chapters were skipped." or
                    "Kobo has no read status for these chapters yet; saved chapters were skipped."))
            end)
        end },
        { text = "Queue next volume…", callback = function()
            self:volumeSize(source, manga)
        end },
        { text = "Categories", callback = function() self:assignCategory(entry) end },
        { text = entry.anilist and ("AniList: " .. entry.anilist.title) or "Link to AniList…",
            callback = function() self:linkAniList(entry) end },
        { text = "View / send AniList chapter progress", callback = function() self:track(entry) end },
    }
    self:menu(manga.title, items)
end
function Manga:volumeSize(source, manga)
    local choices = {}
    for _, size in ipairs({5, 10, 20}) do
        choices[#choices + 1] = { text = size .. " chapters", callback = function()
            self:queueVolume(source, manga, size)
        end }
    end
    choices[#choices + 1] = { text = "Custom (2–20)", callback = function()
        self:input("Chapters in next volume (2–20)", "5", function(value)
            local count = tonumber(value)
            if not count or count % 1 ~= 0 or count < 2 or count > 20 then
                return self:message("Choose a whole number from 2 to 20.")
            end
            self:queueVolume(source, manga, count)
        end)
    end }
    self:menu("Next volume · " .. manga.title, choices)
end
function Manga:queueVolume(source, manga, count)
    if not source.chapters then return self:message("This source adapter is unavailable.") end
    self:online(function()
        local entry = self:entry(source, manga)
        self:refreshReadStatus(entry)
        local chapters = ordered_chapters(source:chapters(self.http, manga))
        local selected = self.queue:selectVolume(source, manga, chapters, entry, count)
        if #selected == 0 then return self:message("No ungrouped chapters remain for another volume.") end
        local function enqueue()
            local job, current = self.queue:enqueueVolume(source, manga, chapters, entry, count)
            if not job then return self:message("No ungrouped chapters remain for another volume.") end
            self:message(string.format("Volume queued: %s to %s (%d chapters). Open Downloads to watch it.",
                current[1].title, current[#current].title, #current))
        end
        local gaps = self.queue.numberGaps(selected)
        local missing = {}
        for index, gap in ipairs(gaps) do
            if index > 3 then missing[#missing + 1] = "…"; break end
            missing[#missing + 1] = gap.first == gap.last and tostring(gap.first)
                or (gap.first .. "–" .. gap.last)
        end
        local prompt = string.format("Queue %d chapters from %s to %s?",
            #selected, selected[1].title, selected[#selected].title)
        if #gaps > 0 then
            prompt = prompt .. "\n\nChapter number(s) " .. table.concat(missing, ", ")
                .. " are not in this volume. They may already be read/grouped or absent from the source."
        end
        UIManager:show(ConfirmBox:new{
            text = prompt,
            ok_text = "Queue chapters",
            cancel_text = "Cancel",
            ok_callback = enqueue,
        })
    end)
end
function Manga:showChapters(source, manga)
    if not source.chapters then return self:message("This source adapter is unavailable.") end
    self:online(function()
        local entry = self:entry(source, manga)
        self:refreshReadStatus(entry)
        local chapters = ordered_chapters(source:chapters(self.http, manga))
        if #chapters == 0 then return self:message("No downloadable chapters in this source/language.") end
        local rows = {}
        for index, chapter in ipairs(chapters) do
            local downloaded = entry.downloads and entry.downloads[tostring(chapter.id)]
            local saved = downloaded and downloaded.path and lfs.attributes(downloaded.path, "mode") == "file"
            local state = entry.read and entry.read[tostring(chapter.id)] and "Read"
                or saved and "Downloaded" or "Not downloaded"
            for _, job in ipairs(self.queue:list()) do
                if job.kind ~= "volume" and job.chapter and job.source_id == source.id
                    and tostring(job.manga.id) == tostring(manga.id)
                    and tostring(job.chapter.id) == tostring(chapter.id)
                    and (job.status == "queued" or job.status == "downloading") then
                    state = job.status == "queued" and "Queued"
                        or string.format("Downloading %d/%d", job.done or 0, job.total or 0)
                    break
                end
            end
            rows[#rows + 1] = { text = "[" .. state .. "]  " .. chapter.title,
                callback = function() self:chapter(source, manga, chapters, index) end }
        end
        self:menu(manga.title .. " · oldest first", rows)
    end)
end
function Manga:chapter(source, manga, chapters, index)
    local chapter = chapters[index]
    local entry = self:entry(source, manga)
    local id = tostring(chapter.id)
    local record = entry.downloads and entry.downloads[id]
    local saved = record and record.path and lfs.attributes(record.path, "mode") == "file"
    local rows = {
        { text = saved and "Already downloaded" or "Queue this chapter", callback = function()
            if saved then return self:message("This chapter is already saved for Kobo's reader.") end
            self.queue:enqueue(source, manga, chapter)
            self:message("Queued " .. chapter.title .. ". Open Downloads to watch progress.")
        end },
        { text = "Queue this and next 4 not downloaded", callback = function()
            local queued, seen = 0, {}
            for pos = index, #chapters do
                local row = chapters[pos]
                local row_id = tostring(row.id)
                local existing = entry.downloads and entry.downloads[row_id]
                if not seen[row_id] and not (entry.read and entry.read[row_id])
                    and not (existing and existing.path and lfs.attributes(existing.path, "mode") == "file") then
                    local _, added = self.queue:enqueue(source, manga, row)
                    if added then queued = queued + 1 end
                    seen[row_id] = true
                    if queued >= 5 then break end
                end
            end
            self:message(queued .. " chapter(s) queued. Open Downloads to watch progress.")
        end },
        { text = (entry.read and entry.read[id]) and "Mark unread" or "Mark read", callback = function()
            entry.read_manual = entry.read_manual or {}
            entry.read = entry.read or {}
            local value = not entry.read[id]
            entry.read_manual[id], entry.read[id] = value, value
            self:save()
            self:showChapters(source, manga)
        end },
    }
    if saved then
        rows[#rows + 1] = { text = "Read in KOReader", callback = function()
            local ok, opened, err = pcall(Reader.open, record.path, record.volume_member)
            if not ok then self:message("Could not open this CBZ: " .. tostring(opened))
            elseif not opened then self:message(err or "Could not open this CBZ.") end
        end }
        rows[#rows + 1] = { text = "File in Kobo library", callback = function()
            self:message("Saved as " .. record.path .. "\nReturn to Kobo, choose Import manga, then find it in My Books.")
        end }
    end
    self:menu(chapter.title, rows)
end
function Manga:linkAniList(entry)
    self:input("Find matching AniList manga", entry.manga.title, function(query)
        self:online(function()
            local rows = {}
            for _, match in ipairs(AniList.search(self.http, query)) do
                rows[#rows + 1] = { text = match.title .. " (#" .. match.id .. ")", callback = function()
                    entry.anilist = match
                    self:save()
                    self:message("Linked to " .. match.title .. ". No progress has been sent.")
                end }
            end
            if #rows == 0 then return self:message("No AniList matches.") end
            self:menu("Choose the correct AniList edition", rows)
        end)
    end)
end
function Manga:track(entry)
    if not entry.anilist then return self:message("Link this manga to AniList first.") end
    local token = self.settings:readSetting("anilist_token")
    self:online(function()
        local current = AniList.progress(self.http, token, entry.anilist.id)
        self:input("AniList has " .. current.progress .. " chapters. Enter chapters read:", tostring(current.progress), function(value)
            local count = tonumber(value)
            if not count or count < 0 or count % 1 ~= 0 then return self:message("Enter a non-negative whole chapter number.") end
            UIManager:show(ConfirmBox:new{
                text = "Send chapter progress " .. count .. " to AniList for " .. entry.anilist.title .. "?",
                ok_text = "Sync", ok_callback = function()
                    self:online(function()
                        local result = AniList.sync(self.http, token, entry.anilist.id, count)
                        self:message("AniList progress: " .. result.progress .. (result.updated and " (updated)." or " (already at or beyond this chapter)."))
                    end)
                end,
            })
        end)
    end)
end
function Manga:configure()
    self:menu("Manga Library settings", {
        { text = "Download folder", callback = function()
            self:input("Download folder (absolute path)", self.settings:readSetting("download_dir") or "/mnt/onboard/Manga", function(path)
                if path:sub(1, 1) ~= "/" or path == "/" or path:find("%z") or path:find("/%.%./") then
                    return self:message("Choose an absolute path to a dedicated manga folder.")
                end
                self.settings:saveSetting("download_dir", path); self:save()
            end)
        end },
        { text = "Set AniList access token", callback = function()
            self:input("AniList token (see ANILIST.md; blank removes it)", "", function(token)
                token = token:match("^%s*(.-)%s*$")
                self.settings:saveSetting("anilist_token", token ~= "" and token or nil)
                self:save()
                self:message("AniList token setting saved locally.")
            end, true)
        end },
        { text = "Import AniList token from USB file", callback = function()
            local path = DataStorage:getSettingsDir() .. "/mangalibrary-anilist-token.txt"
            local ok, token = pcall(TokenFile.load, path)
            if not ok then return self:message("Could not import token. Place a plain text file at " ..
                path .. " with only the access token, then retry.") end
            self.settings:saveSetting("anilist_token", token)
            self.settings:flush()
            local removed = os.remove(path)
            self:message(removed and "AniList token imported. Use Check AniList account to verify it."
                or "AniList token imported, but its USB import file could not be removed. Delete that file manually.")
        end },
        { text = "Check AniList account", callback = function()
            self:online(function()
                local viewer = AniList.viewer(self.http, self.settings:readSetting("anilist_token"))
                self:message("Connected to AniList as " .. viewer.name)
            end)
        end },
        { text = "About / source compatibility", callback = function()
            self:message("Standalone native sources; Android APKs cannot run directly. Install reviewed Lua adapters in this plugin's sources folder, then restart KOReader. WeebCentral may block this device's connection. See README.md for support and limitations.")
        end },
    })
end
return Manga
