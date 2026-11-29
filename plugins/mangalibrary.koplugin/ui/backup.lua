-- Backup / restore (Mihon .tachibk) and SyncYomi sync.
local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local BackupScreen = Kit.Screen:extend{ name = "mangalibrary_backup", swipe_back = true }

function BackupScreen:setup()
    self.page = 1
    self.log = {}
end

function BackupScreen:onShown()
    if self.mode == "create" and not self.done then self:create()
    elseif self.mode == "sync" and not self.done then self:sync() end
end

function BackupScreen:dirs()
    local app = self.app
    local dirs = { "/mnt/onboard/Mihon", app:downloadDir() .. "/backups", app:downloadDir(), DataStorage:getFullDataDir(),
        DataStorage:getSettingsDir(), "/mnt/onboard", "/mnt/onboard/Download", "/mnt/sd", "/mnt/us",
        "/mnt/ext1", "/sdcard/Download", os.getenv("HOME") }
    return dirs
end

function BackupScreen:files()
    local files, seen = {}, {}
    for _, dir in ipairs(self:dirs()) do
        if dir and lfs.attributes(dir, "mode") == "directory" then
            for name in lfs.dir(dir) do
                if name:match("%.tachibk$") or name:match("%.proto%.gz$") then
                    local path = dir .. "/" .. name
                    if not seen[path] then
                        seen[path] = true
                        local attr = lfs.attributes(path) or {}
                        files[#files + 1] = { path = path, name = name, time = attr.modification or 0, size = attr.size or 0 }
                    end
                end
            end
        end
    end
    table.sort(files, function(a, b) return a.time > b.time end)
    return files
end

function BackupScreen:build()
    local app, m = self.app, self.m
    local titles = { create = "Create backup", restore = "Restore backup", sync = "Sync" }
    local y = self:topBar{ title = titles[self.mode] or "Backup", subtitle = self.status, back = function() app:pop() end }
    if self.mode == "restore" and not self.busy and not self.done then
        local files = self:files()
        if #files == 0 then
            return self:centerMessage("No .tachibk files found.\n\nCopy a Mihon backup over USB into the " ..
                app:downloadDir() .. "/backups folder (or the device root), then come back.", y, m.h - y, { icon = "storage" })
        end
        self:text("Choose a backup", m.pad, y + S(8), m.w, { size = 13, bold = true, color = Kit.DARK })
        y = y + S(34)
        local row_h = S(60)
        for _, f in ipairs(files) do
            if y + row_h > m.h then break end
            self:text(f.name, m.pad, y + S(8), m.w - 2 * m.pad, { size = 15, bold = true })
            self:text(os.date("%Y-%m-%d %H:%M", f.time) .. " · " .. math.floor(f.size / 1024) .. " KB · " .. f.path:match("(.*)/"),
                m.pad, y + S(33), m.w - 2 * m.pad, { size = 11, color = Kit.DARK })
            self:rect(m.pad, y + row_h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
            self:hit(0, y, m.w, row_h, function() self:restore(f.path) end)
            y = y + row_h
        end
        return
    end
    local text = table.concat(self.log, "\n")
    if text == "" then text = "Working…" end
    self:textbox(text, m.pad, y + m.pad, m.w - 2 * m.pad, m.h - y - 2 * m.pad - S(60), { size = 14 })
    if self.done then
        self:button("Done", m.pad, m.h - S(56), m.w - 2 * m.pad, S(44), function() app:pop() end, "filled")
    end
end

function BackupScreen:say(line)
    self.log[#self.log + 1] = line
    if not self.closed then self:refresh() end
end

-- Map a Mihon source to one of ours.
function BackupScreen:resolver()
    local app = self.app
    local by_name = {}
    for id, source in pairs(app.sources) do
        by_name[(source.name or ""):lower():gsub("%s*%(.-%)", "")] = id
        if source.mihon_id then by_name["#" .. tostring(source.mihon_id)] = id end
    end
    return function(mihon_id, name)
        mihon_id = tostring(mihon_id)
        if app.sources["suwayomi:" .. mihon_id] then return "suwayomi:" .. mihon_id end
        if by_name["#" .. mihon_id] then return by_name["#" .. mihon_id] end
        local n = (name or ""):lower():gsub("%s*%(.-%)", "")
        if n == "mangadex" then return "mangadex" end
        if n == "weeb central" or n == "weebcentral" then return "weebcentral" end
        return by_name[n]
    end
end

-- Apply a synced library to the live one, in place: existing entry objects
-- are updated (open screens and the download queue hold them), files and
-- history stay local, and entries added while the sync ran are kept.
local LOCAL_ONLY = { downloads = true, history = true, last_page = true, viewer = true }
function BackupScreen.applySynced(app, before, synced)
    for key in pairs(before) do
        local entry = app.library[key]
        if entry and synced[key] == nil then
            if entry.downloads and next(entry.downloads) then
                entry.favorite = false -- removed elsewhere; keep the files
            else
                app.library[key] = nil
            end
        end
    end
    for key, incoming in pairs(synced) do
        local entry = app.library[key]
        if not entry then
            app.library[key] = incoming
        else
            for field, value in pairs(incoming) do
                if not LOCAL_ONLY[field] then entry[field] = value end
            end
            for field in pairs(entry) do
                if incoming[field] == nil and not LOCAL_ONLY[field] and field ~= "chapters" and field ~= "fetched" then
                    entry[field] = nil
                end
            end
            if incoming.history and (not entry.history or (incoming.history.time or 0) > (entry.history.time or 0)) then
                entry.history = incoming.history
            end
        end
    end
end

-- Merge restored entries into the live library (never replaces the table:
-- the download queue shares it).
function BackupScreen:merge(restored)
    local app = self.app
    local added, updated = 0, 0
    for key, incoming in pairs(restored.library or {}) do
        local current = app.library[key]
        if not current then
            app.library[key] = incoming
            added = added + 1
        else
            updated = updated + 1
            current.favorite = current.favorite or incoming.favorite
            current.read = current.read or {}
            for id, v in pairs(incoming.read or {}) do if v then current.read[id] = true end end
            current.bookmarks = current.bookmarks or {}
            for id, v in pairs(incoming.bookmarks or {}) do if v then current.bookmarks[id] = true end end
            if not current.chapters or #current.chapters == 0 then current.chapters = incoming.chapters end
            current.trackers = current.trackers or incoming.trackers
            if incoming.history and (not current.history or (incoming.history.time or 0) > (current.history.time or 0)) then
                current.history = incoming.history
            end
            local cats = {}
            for _, c in ipairs(current.categories or {}) do cats[c] = true end
            for _, c in ipairs(incoming.categories or {}) do
                if not cats[c] then current.categories = current.categories or {}; table.insert(current.categories, c) end
            end
        end
    end
    local have = {}
    for _, c in ipairs(app.categories) do have[c] = true end
    for _, c in ipairs(restored.categories or {}) do
        if not have[c] then app.categories[#app.categories + 1] = c end
    end
    app:save()
    return added, updated
end

function BackupScreen:restore(path)
    local app = self.app
    self.busy = true
    self.status = "Restoring…"
    self:say("Reading " .. path)
    local resolve = self:resolver()
    -- Resolution needs our source table, which the child process inherits.
    app:job(function()
        local Backup = dofile(app.HERE .. "backup.lua")
        local backup = Backup.read(path)
        return Backup.toLibrary(backup, { resolve_source = resolve,
            suwayomi_fallback = app.settings:readSetting("suwayomi") ~= nil })
    end, function(result)
        local added, updated = self:merge(result)
        local unknown = result.unknown_sources or {}
        self:say(string.format("Added %d manga, merged %d existing.", added, updated))
        local n = 0
        for _ in pairs(unknown) do n = n + 1 end
        if n > 0 then
            local names = {}
            for id, info in pairs(unknown) do
                names[#names + 1] = "• " .. tostring(type(info) == "table" and (info.name or id) or info)
            end
            self:say("\n" .. n .. " source(s) have no match here; their manga were kept with the original links:\n" ..
                table.concat(names, "\n") .. "\n\nInstall matching extensions (or connect Suwayomi), then use Browse → Migrate.")
        end
        self.busy, self.done, self.status = false, true, nil
        if not self.closed then self:refresh() end
    end, function(err)
        self:say("Restore failed:\n" .. tostring(err))
        self.busy, self.done, self.status = false, true, nil
        if not self.closed then self:refresh() end
    end, { timeout = 300 })
end

function BackupScreen:create()
    local app = self.app
    self.busy = true
    local dir = app:downloadDir() .. "/backups"
    local path = dir .. "/mangalibrary_" .. os.date("%Y-%m-%d_%H-%M") .. ".tachibk"
    self:say("Writing " .. path)
    local library, categories = app.library, app.categories
    app:job(function()
        local Backup = dofile(app.HERE .. "backup.lua")
        if lfs.attributes(app:downloadDir(), "mode") ~= "directory" then lfs.mkdir(app:downloadDir()) end
        if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
        local backup = Backup.fromLibrary(library, categories)
        Backup.write(path, backup)
        return { path = path, count = #(backup.backupManga or backup.manga or {}) }
    end, function(r)
        self:say("Saved " .. tostring(r.count) .. " manga.\n\nThis file can be restored in Mihon (More → Backup and restore) or here.")
        self.busy, self.done = false, true
        if not self.closed then self:refresh() end
    end, function(err)
        self:say("Backup failed:\n" .. tostring(err))
        self.busy, self.done = false, true
        if not self.closed then self:refresh() end
    end, { timeout = 300 })
end

function BackupScreen:sync()
    local app = self.app
    local cfg = app.settings:readSetting("syncyomi")
    if not (cfg and cfg.url and cfg.api_key) then
        self:say("Set the SyncYomi server URL and API key first (Data and storage).")
        self.done = true
        return self:refresh()
    end
    self.busy = true
    self:say("Syncing with " .. cfg.url .. "…")
    local library, categories = app.library, app.categories
    local before = {}
    for k in pairs(app.library) do before[k] = true end
    local resolve = self:resolver()
    local state = app.settings:readSetting("sync_state") or {}
    local foreign = DataStorage:getSettingsDir() .. "/mangalibrary-sync-foreign.lua"
    app:online(function()
        app:job(function(http)
            local Sync = dofile(app.HERE .. "sync.lua")
            local client = Sync.new(http, { url = cfg.url, api_key = cfg.api_key,
                allow_http = cfg.url:match("^http://") ~= nil, state = state,
                resolve_source = resolve, suwayomi_fallback = app.settings:readSetting("suwayomi") ~= nil,
                foreign_path = foreign })
            local _, _, stats = client:syncNow(library, categories)
            -- syncNow edits the (child's copy of the) tables; send them back.
            return { library = library, categories = categories, state = client.state, stats = stats }
        end, function(result)
            result = result or {}
            -- Replace contents in place: the download queue shares these tables.
            if type(result.library) == "table" then
                BackupScreen.applySynced(app, before, result.library)
            end
            if type(result.categories) == "table" then
                for i = #app.categories, 1, -1 do app.categories[i] = nil end
                for i, c in ipairs(result.categories) do app.categories[i] = c end
            end
            app.settings:saveSetting("sync_state", result.state)
            app.settings:saveSetting("last_sync", os.time())
            app:save()
            local stats = result.stats or {}
            local parts = {}
            for k, v in pairs(stats) do
                if type(v) ~= "table" then parts[#parts + 1] = k .. ": " .. tostring(v) end
            end
            table.sort(parts)
            self:say("Sync complete.\n" .. table.concat(parts, "\n"))
            self.busy, self.done = false, true
            if not self.closed then self:refresh() end
        end, function(err)
            self:say("Sync failed:\n" .. tostring(err))
            self.busy, self.done = false, true
            if not self.closed then self:refresh() end
        end, { timeout = 300 })
    end)
end

return BackupScreen
