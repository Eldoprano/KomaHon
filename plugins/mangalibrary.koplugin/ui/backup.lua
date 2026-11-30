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
    elseif self.mode == "sync" and not self.done then self:sync()
    elseif self.mode == "import" and not self.done and not self.started then
        self:importConfig(self.url and { url = self.url } or { path = self.path })
    elseif self.mode == "export_config" and not self.done then self:exportConfig() end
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
    local titles = { create = "Create backup", restore = "Restore backup", sync = "Sync",
        import = "Import settings", import_file = "Import settings", export_config = "Export settings" }
    local y = self:topBar{ title = titles[self.mode] or "Backup", subtitle = self.status, back = function() app:pop() end }
    if self.mode == "import_file" and not self.started then return self:buildImportFiles(y) end
    if self.pending then return self:buildConfirm(y) end
    if self.repo_prompt then return self:buildRepoPrompt(y) end
    if self.ext_prompt then return self:buildExtensionPrompt(y) end
    if self.mode == "restore" and not self.busy and not self.done then
        local files = self:files()
        local phone = self:phoneAvailable()
        if #files == 0 then
            local bottom = phone and S(80) or 0
            self:centerMessage("No .tachibk files found.\n\n" .. (phone and "Upload one from your phone, or copy" or "Copy") ..
                " a Mihon backup over USB into the " .. app:downloadDir() .. "/backups folder (or the device root), then come back.",
                y, m.h - y - bottom, { icon = "storage" })
            if phone then
                self:button("Upload from your phone", m.pad * 3, m.h - S(72), m.w - 6 * m.pad, S(50),
                    function() self:fromPhone() end, "filled")
            end
            return
        end
        if phone then
            self:button("Upload from your phone", m.pad, y + S(10), m.w - 2 * m.pad, S(46), function() self:fromPhone() end)
            y = y + S(62)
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
        self:button("Done", m.edge, m.h - S(64), m.w - 2 * m.edge, S(44), function() app:pop() end, "filled")
    end
end

function BackupScreen:say(line)
    self.log[#self.log + 1] = line
    if not self.closed then self:refresh() end
end

-- Merge restored entries into the live library (never replaces the table:
-- the download queue shares it).
function BackupScreen:merge(restored)
    local app = self.app
    local added, updated = 0, 0
    for key, incoming in pairs(restored.library or {}) do
        -- Mihon sources the server does not run yet (offerExtensions).
        local sid = type(incoming.source) == "string" and incoming.source:match("^suwayomi:(%-?%d+)$")
        if sid and not app.sources[incoming.source] and incoming.favorite ~= false then
            self.restored_sources = self.restored_sources or {}
            local mihon = incoming.mihon or {}
            self.restored_sources[sid] = self.restored_sources[sid]
                or { id = sid, name = mihon.source_name, lang = mihon.lang or (incoming.manga or {}).lang }
        end
        local current = app.library[key]
        -- Only the manga in the backup are written again.
        app.dirty_keys = app.dirty_keys or {}
        app.dirty_keys[key] = true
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
            -- Page within a chapter: the furthest one wins.
            for id, page in pairs(incoming.last_page or {}) do
                current.last_page = current.last_page or {}
                if (tonumber(page) or 0) > (tonumber(current.last_page[id]) or 0) then current.last_page[id] = page end
            end
            if not current.chapters or #current.chapters == 0 then current.chapters = incoming.chapters end
            -- Tracker links this device does not have yet (an empty table
            -- here must not hide the backup's).
            current.trackers = current.trackers or {}
            for name, link in pairs(incoming.trackers or {}) do
                if current.trackers[name] == nil then current.trackers[name] = link end
            end
            -- Mihon's own data (scanlator filter, notes, source ids for the
            -- way back): taken where this device has none.
            if type(incoming.mihon) == "table" then
                if type(current.mihon) ~= "table" then
                    current.mihon = incoming.mihon
                else
                    for field, value in pairs(incoming.mihon) do
                        if current.mihon[field] == nil then current.mihon[field] = value end
                    end
                end
            end
            if incoming.date_added and (not current.date_added or incoming.date_added < current.date_added) then
                current.date_added = incoming.date_added
            end
            if current.viewer == nil then current.viewer = incoming.viewer end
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
    app.lib_gen = (app.lib_gen or 0) + 1
    app:saveSettings()
    return added, updated
end

-- "Upload from your phone" (ui/backup_phone.lua): shown when the build has a
-- backup drop server (buildconfig backup_url, or next to login_url).
function BackupScreen:phoneAvailable()
    if self.phone_url == nil then
        local ok, PB = pcall(dofile, self.app.HERE .. "phonebackup.lua")
        self.phone_url = ok and PB.url(self.app.HERE) or false
    end
    return self.phone_url ~= false
end

function BackupScreen:fromPhone()
    self.app:open("backup_phone", { on_file = function(path) self:restore(path) end })
end

function BackupScreen:restore(path)
    local app = self.app
    self.busy = true
    self.status = "Restoring…"
    self:say("Reading " .. path)
    local resolve = app:mihonResolver()
    -- Resolution needs our source table, which the child process inherits.
    app:job(function()
        local Backup = dofile(app.HERE .. "backup.lua")
        local backup = Backup.read(path)
        -- Mihon's extension repos (offered to the Suwayomi server afterwards).
        local stores = {}
        for _, st in ipairs(Backup.preferences(backup).extension_stores or {}) do
            if type(st.indexUrl) == "string" and st.indexUrl ~= "" then
                stores[#stores + 1] = { url = st.indexUrl, name = st.name }
            end
        end
        local result = Backup.toLibrary(backup, { resolve_source = resolve, keep_unresolved = true,
            suwayomi_fallback = app:suwayomiConfig() ~= nil })
        result.extension_stores = stores
        return result
    end, function(result)
        local added, updated = self:merge(result)
        local unknown = result.unknown_sources or {}
        self:say(string.format("Added %d manga, merged %d existing.", added, updated))
        local n = 0
        for _ in pairs(unknown) do n = n + 1 end
        if n > 0 then
            local names = {}
            for id, info in pairs(unknown) do
                local name = tostring(type(info) == "table" and (info.name or info.id or id) or info)
                local count = type(info) == "table" and info.count
                names[#names + 1] = "• " .. name .. (count and (" (" .. count .. " manga)") or "")
            end
            table.sort(names)
            self:say("\n" .. n .. " source(s) are not on this device:\n" .. table.concat(names, "\n") ..
                "\n\nTheir manga are in your library with what you had read, but cannot load new chapters" ..
                " or pages yet. Install a matching source in Browse → Extensions (or connect Suwayomi)," ..
                " or move them to another source in Browse → Migrate.")
        end
        self:offerRepos(result.extension_stores or {})
    end, function(err)
        self:say("Restore failed:\n" .. tostring(err))
        self.busy, self.done, self.status = false, true, nil
        if not self.closed then self:refresh() end
    end, { timeout = 300 })
end

-- Extension repos from the restored Mihon backup ---------------------------
-- With a Suwayomi server connected (and already online: a restore from a
-- file never brings Wi-Fi up), the repos the server lacks (compared by
-- Suwayomi.repoBase) are offered; Add appends them, nothing is removed.
-- Failures are reported; the library restore already happened.
local function repo_label(r)
    local where = r.base or r.url
    return "• " .. (r.name and (r.name .. " (" .. where .. ")") or where)
end

function BackupScreen:finishRestore()
    self.repo_prompt, self.status = nil, nil
    -- A settings import with a backup goes on with its own last steps.
    local after = self.after_restore
    self.after_restore = nil
    -- Last step of a restore: the extensions its manga need.
    self:offerExtensions(after or function()
        self.busy, self.done, self.status = false, true, nil
        if not self.closed then self:refresh() end
    end)
end

-- Extensions the restored manga need ----------------------------------------
-- The manga of a Mihon backup belong to Mihon extensions. Those the Suwayomi
-- server does not run yet are offered once, by name: Install puts them on the
-- server one after another (never several requests at once: the KomaHon
-- server limits how fast it is asked); "Not now" leaves it to the install on
-- demand when such a manga is opened (App:installSuwayomiSource). Only when
-- already online: a restore from a file never brings Wi-Fi up.
-- `next` runs when this step is over, whatever happened.
function BackupScreen:offerExtensions(next)
    local app = self.app
    local wanted = {}
    for sid, w in pairs(self.restored_sources or {}) do
        -- Without the source's name there is nothing to look for.
        if not app.sources["suwayomi:" .. sid] and type(w.name) == "string" and w.name ~= "" then
            wanted[#wanted + 1] = w
        end
    end
    self.restored_sources = nil
    local cfg = app:suwayomiConfig()
    if #wanted == 0 or not (cfg and cfg.url) then return next() end
    if not app:isOnline() then
        self:say("\nSome of these manga use extensions the Suwayomi server does not run yet. Each one is installed"
            .. " when you open such a manga with Wi-Fi on.")
        return next()
    end
    self.status = "Checking extensions…"
    if not self.closed then self:refresh() end
    app:job(function(http)
        local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
        return Suwayomi.new(http, cfg):missingExtensions(wanted, http)
    end, function(r)
        self.status = nil
        local unknown = r.unknown or {}
        if #unknown > 0 then
            local names = {}
            for _, u in ipairs(unknown) do names[#names + 1] = "• " .. tostring(u.name or u.id) end
            table.sort(names)
            self:say("\nNo extension in the server's repos for:\n" .. table.concat(names, "\n"))
        end
        if not r.install or #r.install == 0 then return next() end
        self.ext_prompt = { install = r.install, cfg = cfg, next = next }
        if not self.closed then self:refresh() end
    end, function(err)
        self.status = nil
        self:say("\nCould not check the extensions these manga need:\n" .. tostring(err))
        next()
    end, { timeout = 120 })
end

function BackupScreen.extensionQuestion(n)
    if n == 1 then return "Your backup uses 1 extension that isn't installed yet. Install it now?" end
    return "Your backup uses " .. n .. " extensions that aren't installed yet. Install them now?"
end

function BackupScreen:buildExtensionPrompt(y)
    local m = self.m
    local list = self.ext_prompt.install
    local lines = {}
    for _, e in ipairs(list) do lines[#lines + 1] = "• " .. tostring(e.name) end
    local text = table.concat(self.log, "\n") .. "\n\n" .. BackupScreen.extensionQuestion(#list) .. "\n" .. table.concat(lines, "\n")
    self:textbox(text, m.pad, y + m.pad, m.w - 2 * m.pad, m.h - y - 2 * m.pad - S(60), { size = 14 })
    local bw = math.floor((m.w - 2 * m.edge - m.pad) / 2)
    self:button("Not now", m.edge, m.h - S(64), bw, S(44), function() self:skipExtensions() end)
    self:button("Install", m.w - m.edge - bw, m.h - S(64), bw, S(44), function() self:installExtensions() end, "filled")
end

function BackupScreen:skipExtensions()
    local prompt = self.ext_prompt
    if not prompt then return end
    self.ext_prompt = nil
    self:say("\nExtensions not installed. Each one is installed when you open a manga that needs it.")
    prompt.next()
end

function BackupScreen:installExtensions()
    local app = self.app
    local prompt = self.ext_prompt
    if not prompt then return end
    self.ext_prompt = nil
    local list, cfg = prompt.install, prompt.cfg
    local installed, failed = 0, {}
    local function finish()
        -- The fresh lists, once, at the end.
        self.status = "Loading sources…"
        if not self.closed then self:refresh() end
        app:job(function(http)
            local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
            local client = Suwayomi.new(http, cfg)
            return { ext = client:extensions({ cached = true }, http), src = client:sources(nil, http) }
        end, function(r)
            app.extensions:storeSuwayomiExtensions(r.ext)
            app.settings:saveSetting("suwayomi_sources", r.src)
            app:saveSettings()
            app:loadSources()
            app.extensions:invalidate()
            self.status = nil
            self:say("\nInstalled " .. installed .. (installed == 1 and " extension." or " extensions."))
            if #failed > 0 then self:say("Could not install:\n" .. table.concat(failed, "\n")) end
            prompt.next()
        end, function(err)
            self.status = nil
            self:say("\nInstalled " .. installed .. (installed == 1 and " extension" or " extensions")
                .. ", but could not reload the sources:\n" .. tostring(err))
            if #failed > 0 then self:say("Could not install:\n" .. table.concat(failed, "\n")) end
            prompt.next()
        end, { timeout = 120 })
    end
    -- One at a time: the next request starts when the last one is answered.
    local function step(i)
        local e = list[i]
        if not e or self.closed then return finish() end
        self.status = "Installing " .. i .. "/" .. #list .. ": " .. tostring(e.name)
        if not self.closed then self:refresh() end
        app:job(function(http)
            local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
            Suwayomi.new(http, cfg):installExtension(e.pkg, http)
            return true
        end, function()
            installed = installed + 1
            step(i + 1)
        end, function(err)
            failed[#failed + 1] = "• " .. tostring(e.name) .. ": " .. tostring(err)
            step(i + 1)
        end, { timeout = 300 })
    end
    step(1)
end

function BackupScreen:offerRepos(stores)
    local app = self.app
    local n = #stores
    if n == 0 then return self:finishRestore() end
    local plural = n == 1 and " extension repo" or " extension repos"
    local cfg, shared = app:suwayomiConfig()
    if not (cfg and cfg.url) then
        self:say("\nThe backup lists " .. n .. plural .. ". They are used through a Suwayomi server" ..
            " (Settings → Suwayomi server); restore again after connecting one to add them.")
        return self:finishRestore()
    end
    if shared then
        -- The same server for everybody: nothing is added to it.
        self:say("\nThe backup lists " .. n .. plural .. ". The KomaHon server picks its extension" ..
            " repositories; with your own Suwayomi server (Settings → Suwayomi server) they can be added.")
        return self:finishRestore()
    end
    if not app:isOnline() then
        self:say("\nThe backup lists " .. n .. plural .. ". Connect to Wi-Fi and restore it again to add the" ..
            " ones your Suwayomi server is missing.")
        return self:finishRestore()
    end
    self.status = "Checking Suwayomi extension repos…"
    if not self.closed then self:refresh() end
    app:job(function(http)
        local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
        local client = Suwayomi.new(http, cfg)
        local missing, skipped = Suwayomi.missingRepos((client:repos(http)), stores)
        return { missing = missing, skipped = skipped }
    end, function(r)
        self.status = nil
        if r.skipped and #r.skipped > 0 then
            local lines = {}
            for _, s in ipairs(r.skipped) do lines[#lines + 1] = repo_label(s) end
            self:say("\nNot offered (Suwayomi needs https:// repos):\n" .. table.concat(lines, "\n"))
        end
        if not r.missing or #r.missing == 0 then
            if not r.skipped or #r.skipped == 0 then self:say("\nYour Suwayomi server already has the backup's extension repos.") end
            return self:finishRestore()
        end
        self.repo_prompt = { missing = r.missing, cfg = cfg }
        if not self.closed then self:refresh() end
    end, function(err)
        self:say("\nCould not check your Suwayomi server's extension repos:\n" .. tostring(err))
        self:finishRestore()
    end, { timeout = 60 })
end

function BackupScreen:buildRepoPrompt(y)
    local m = self.m
    local missing = self.repo_prompt.missing
    local lines = {}
    for _, r in ipairs(missing) do lines[#lines + 1] = repo_label(r) end
    local text = table.concat(self.log, "\n") .. "\n\nAdd " .. #missing ..
        (#missing == 1 and " extension repo" or " extension repos") ..
        " from the backup to your Suwayomi server?\n" .. table.concat(lines, "\n")
    self:textbox(text, m.pad, y + m.pad, m.w - 2 * m.pad, m.h - y - 2 * m.pad - S(60), { size = 14 })
    local bw = math.floor((m.w - 2 * m.edge - m.pad) / 2)
    self:button("Skip", m.edge, m.h - S(64), bw, S(44), function() self:skipRepos() end)
    self:button("Add", m.w - m.edge - bw, m.h - S(64), bw, S(44), function() self:addRepos() end, "filled")
end

function BackupScreen:skipRepos()
    if not self.repo_prompt then return end
    self.repo_prompt = nil
    self:say("\nExtension repos not added.")
    self:finishRestore()
end

function BackupScreen:addRepos()
    local app = self.app
    local prompt = self.repo_prompt
    if not prompt then return end
    self.repo_prompt = nil
    self.status = "Adding extension repos…"
    if not self.closed then self:refresh() end
    app:job(function(http)
        local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
        return Suwayomi.new(http, prompt.cfg):addMissingRepos(prompt.missing, http)
    end, function(r)
        if r.ext then app.extensions:storeSuwayomiExtensions(r.ext) end
        if r.src then app.settings:saveSetting("suwayomi_sources", r.src) end
        if r.ext or r.src then
            app:saveSettings()
            app:loadSources()
            app.extensions:invalidate()
        end
        local added, failed = r.added or {}, r.failed or {}
        if #added > 0 then
            self:say("\nAdded " .. #added .. (#added == 1 and " extension repo" or " extension repos") ..
                " to your Suwayomi server. Their extensions are in Browse → Extensions.")
        elseif #failed == 0 then
            self:say("\nYour Suwayomi server already has these extension repos.")
        end
        if #failed > 0 then
            local lines = {}
            for _, f in ipairs(failed) do lines[#lines + 1] = repo_label(f) .. ": " .. tostring(f.error) end
            self:say("\nCould not add:\n" .. table.concat(lines, "\n"))
        end
        self:finishRestore()
    end, function(err)
        self:say("\nCould not add the extension repos to your Suwayomi server:\n" .. tostring(err))
        self:finishRestore()
    end, { timeout = 180 })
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

-- Settings import (configimport.lua) ------------------------------------------
function BackupScreen:buildImportFiles(y)
    local app, m = self.app, self.m
    local CI = dofile(app.HERE .. "configimport.lua")
    local files = CI.findFiles(self:dirs())
    if #files == 0 then
        return self:centerMessage("No settings file found.\n\nCopy mangalibrary-config.json (made with Export " ..
            "settings), a text file with a link to it, or a Mihon backup to the top of the device or to " ..
            app:downloadDir() .. "/backups, then come back.", y, m.h - y, { icon = "storage" })
    end
    self:text("Choose a file", m.pad, y + S(8), m.w, { size = 13, bold = true, color = Kit.DARK })
    y = y + S(34)
    local row_h = S(60)
    local labels = { settings = "Settings", link = "Link", backup = "Mihon backup" }
    for _, f in ipairs(files) do
        if y + row_h > m.h then break end
        self:text(f.name, m.pad, y + S(8), m.w - 2 * m.pad, { size = 15, bold = true })
        self:text(labels[f.kind] .. " · " .. os.date("%Y-%m-%d %H:%M", f.time) .. " · " ..
            math.max(1, math.floor(f.size / 1024)) .. " KB · " .. f.path:match("(.*)/"),
            m.pad, y + S(33), m.w - 2 * m.pad, { size = 11, color = Kit.DARK })
        self:rect(m.pad, y + row_h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
        self:hit(0, y, m.w, row_h, function() self:importConfig({ path = f.path }) end)
        y = y + row_h
    end
end

function BackupScreen:buildConfirm(y)
    local app, m = self.app, self.m
    local CI = dofile(app.HERE .. "configimport.lua")
    local text = "This will change:\n\n" .. CI.summaryText(self.pending.summary)
    self:textbox(text, m.pad, y + m.pad, m.w - 2 * m.pad, m.h - y - 2 * m.pad - S(60), { size = 14 })
    local bw = math.floor((m.w - 2 * m.edge - m.pad) / 2)
    self:button("Cancel", m.edge, m.h - S(64), bw, S(44), function()
        self.pending = nil
        self:say("Nothing was changed.")
        self.done = true
        if not self.closed then self:refresh() end
    end)
    if self.pending.summary.changes > 0 then
        self:button("Apply", m.w - m.edge - bw, m.h - S(64), bw, S(44), function() self:applyImport() end, "filled")
    end
end

-- source = { url = } or { path = }. Downloads/reads, validates and shows what
-- would change; nothing is applied before the user taps Apply.
function BackupScreen:importConfig(source)
    local app = self.app
    self.started, self.busy = true, true
    self.status = "Checking…"
    self.log = {}
    local CI = dofile(app.HERE .. "configimport.lua")
    self:say(source.url and ("Downloading " .. CI.displayUrl(source.url) .. "…") or ("Reading " .. tostring(source.path)))
    local function run()
        local resolve = app:mihonResolver()
        local suwayomi = app:suwayomiConfig() ~= nil
        app:job(function(http)
            local Import = dofile(app.HERE .. "configimport.lua")
            return Import.prepare(http, source, { resolve_source = resolve, suwayomi_fallback = suwayomi })
        end, function(parsed)
            self.busy, self.status = false, nil
            if type(parsed) ~= "table" then
                self:say("Import failed: no result")
                self.done = true
            else
                self.pending = { parsed = parsed, summary = CI.summary(app, parsed) }
            end
            if not self.closed then self:refresh() end
        end, function(err)
            self.busy, self.status = false, nil
            self:say("Import failed:\n" .. tostring(err))
            self.done = true
            if not self.closed then self:refresh() end
        end, { timeout = 300 })
    end
    if source.url then app:online(run) else run() end
end

function BackupScreen:applyImport()
    local app = self.app
    local pending = self.pending
    if not pending then return end
    self.pending = nil
    local CI = dofile(app.HERE .. "configimport.lua")
    local ok, report = pcall(CI.apply, app, pending.parsed, { merge = function(restored) return self:merge(restored) end })
    self.log = {}
    if ok then
        self:say("Imported.\n\n" .. table.concat(report, "\n"))
        if self.auto and self.path then
            self:say("\n" .. self.path .. " holds your passwords. Delete it from the device once everything works.")
        end
        self.result = report
        self.busy = true
        local parsed = pending.parsed
        local function finish()
            self.busy, self.status = false, nil
            if app:syncConfigured() and parsed.config and parsed.config.syncyomi then
                -- Fetch the library right away instead of sending the user to Sync now.
                self:say("")
                self.done = true
                return self:sync()
            end
            self.done = true
            if not self.closed then self:refresh() end
        end
        -- A restored library first asks about the extensions it needs; the
        -- backup a settings file names also about its repositories, as a
        -- restore from that file does.
        local function questions()
            if parsed.extension_stores then
                self.after_restore = finish
                return self:offerRepos(parsed.extension_stores)
            end
            return self:offerExtensions(finish)
        end
        -- A settings file found when KomaHon opened that sets the server:
        -- load its sources now, so Browse works without a visit to
        -- Settings → Suwayomi server.
        if self.auto and parsed.config and parsed.config.suwayomi and app:isOnline() then
            self.status = "Loading the server's sources…"
            if not self.closed then self:refresh() end
            return app.extensions:refresh(function(err)
                self.status = nil
                if err then
                    self:say("\nCould not reach the Suwayomi server:\n" .. tostring(err) ..
                        "\nCheck its address and login in Settings → Suwayomi server.")
                else
                    self:say("\nConnected to the Suwayomi server: " ..
                        #(app.settings:readSetting("suwayomi_sources") or {}) .. " sources.")
                end
                questions()
            end)
        end
        return questions()
    else
        self:say("Import failed:\n" .. tostring(report))
    end
    self.done = true
    self.result = nil
    if not self.closed then self:refresh() end
end

function BackupScreen:exportConfig()
    local app = self.app
    local CI = dofile(app.HERE .. "configimport.lua")
    local dir = app:downloadDir() .. "/backups"
    local path = dir .. "/mangalibrary-config_" .. os.date("%Y-%m-%d_%H-%M") .. ".json"
    local ok, err = pcall(function()
        if lfs.attributes(app:downloadDir(), "mode") ~= "directory" then lfs.mkdir(app:downloadDir()) end
        if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
        CI.writeExport(app, path)
    end)
    if ok then
        self.path = path
        self:say("Saved " .. path .. "\n\nIt contains your SyncYomi API key, tracker logins and server passwords. " ..
            "Copy it to the other device (Import from a file on this device), or upload it somewhere private " ..
            "and use Import settings from a link. Delete it afterwards.")
    else
        self:say("Export failed:\n" .. tostring(err))
    end
    self.done = true
    if not self.closed then self:refresh() end
end

-- Live sync step (App:syncNow polls the job's progress file).
function BackupScreen:onAppChanged(reason)
    if reason == "sync_progress" and self.progress_line and self.app.sync_status then
        local secs = os.time() - (self.app.sync_started or os.time())
        self.log[self.progress_line] = self.app.sync_status .. "… (" .. secs .. " s)"
        if not self.closed then self:refresh() end
    elseif not self.closed and not self.hidden_by_push then
        self:refresh()
    end
end

function BackupScreen:sync()
    local app = self.app
    if not app:syncConfigured() then
        self:say("Set the SyncYomi server URL and API key first (Data and storage).")
        self.done = true
        return self:refresh()
    end
    self.busy = true
    self:say("Syncing with " .. app:syncConfigured().url .. "…")
    self.progress_line = #self.log + 1
    self:say("Starting")
    app:syncNow(function(err, stats)
        self.progress_line = nil
        if err then
            self:say("Sync failed:\n" .. tostring(err))
        else
            stats = stats or {}
            local n = function(k) return tonumber(stats[k]) or 0 end
            local lines = { "Sync complete." }
            if n("added") > 0 then lines[#lines + 1] = n("added") .. " manga added to this device" end
            if n("updated") > 0 then lines[#lines + 1] = n("updated") .. " manga updated from the server" end
            if n("chapters") > 0 then lines[#lines + 1] = n("chapters") .. " chapters with new progress" end
            if stats.uploaded then lines[#lines + 1] = n("uploaded") .. " manga on the server" end
            if n("unresolved") > 0 then
                lines[#lines + 1] = n("unresolved") .. " manga from sources this device cannot open (kept on the server)"
            end
            if #lines == 1 then lines[2] = "Everything was already up to date." end
            self:say(table.concat(lines, "\n"))
        end
        self.busy, self.done = false, true
        if not self.closed then self:refresh() end
    end)
end

return BackupScreen
