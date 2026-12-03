-- Backup / restore (Mihon .tachibk) and SyncYomi sync.
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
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
        self:importConfig({ path = self.path }) end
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
        import = "Import settings" }
    local y = self:topBar{ title = titles[self.mode] or "Backup", subtitle = self.status, back = function() app:pop() end }
    if self.pending then return self:buildConfirm(y) end
    if self.repo_prompt then return self:buildRepoPrompt(y) end
    if self.mode == "restore" and not self.busy and not self.done then
        local files = self:files()
        local phone = self:phoneAvailable()
        if #files == 0 then
            local bottom = phone and S(140) or S(80)
            self:centerMessage("No .tachibk files found.\n\nCopy a Mihon backup over USB into the " ..
                app:downloadDir() .. "/backups folder, or restore it from a link" .. (phone and " or your phone" or "") .. ".",
                y, m.h - y - bottom, { icon = "storage" })
            local by = m.h - S(72)
            self:button("Restore from a link", m.pad * 3, by, m.w - 6 * m.pad, S(50), function() self:fromLink() end,
                phone and "outline" or "filled")
            if phone then
                self:button("Upload from your phone", m.pad * 3, by - S(60), m.w - 6 * m.pad, S(50),
                    function() self:fromPhone() end, "filled")
            end
            return
        end
        local bw = phone and math.floor((m.w - 3 * m.pad) / 2) or (m.w - 2 * m.pad)
        local bx = m.pad
        if phone then
            self:button("From your phone", bx, y + S(10), bw, S(46), function() self:fromPhone() end)
            bx = bx + bw + m.pad
        end
        self:button("From a link", bx, y + S(10), bw, S(46), function() self:fromLink() end)
        y = y + S(62)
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
            local w = self.restored_sources[sid]
                or { id = sid, name = mihon.source_name, lang = mihon.lang or (incoming.manga or {}).lang, count = 0 }
            self.restored_sources[sid] = w
            w.count = w.count + 1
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

-- Restore from a link: a direct link to a Mihon .tachibk on the reader's own
-- site. The file is saved in the backups folder first (progress shown), then
-- restored like any other.
function BackupScreen:fromLink()
    local app = self.app
    local CI = dofile(app.HERE .. "configimport.lua")
    app:input("Link to the backup", app.settings:readSetting("restore_url") or "https://", function(t)
        t = t:match("^%s*(.-)%s*$")
        local url = CI.urlValue(CI.rawUrl(t))
        if not url then return app:message("Enter an http(s) link.") end
        local local_host = CI.isLocalHost(url:match("^%a+://([^/:?#]+)"))
        if url:match("^[Hh][Tt][Tt][Pp]://") and not local_host then
            return app:message("Use an https:// link (plain http only on your home network).")
        end
        app.settings:saveSetting("restore_url", not url:find("[?#]") and url or nil)
        app:saveSettings()
        self:downloadBackup(url, local_host)
    end, { description = "A direct link to a Mihon .tachibk file." })
end

function BackupScreen:downloadBackup(url, allow_http)
    local app = self.app
    local CI = dofile(app.HERE .. "configimport.lua")
    local dir = app:downloadDir() .. "/backups"
    local path = dir .. "/from_link_" .. os.date("%Y-%m-%d_%H-%M-%S") .. ".tachibk"
    local PB = dofile(app.HERE .. "phonebackup.lua")
    self.busy, self.log = true, {}
    self:say("Downloading " .. CI.displayUrl(url))
    self.status = "Starting…"
    self:refresh()
    local function fail(err)
        self:unwatch()
        os.remove(path .. ".part")
        self:say("Download failed:\n" .. tostring(err))
        self.busy, self.done, self.status = false, true, nil
        if not self.closed then self:refresh() end
    end
    app:online(function()
        self:watch(function()
            local f = io.open(path .. ".part", "rb")
            local n = f and f:seek("end")
            if f then f:close() end
            return n and ("Downloading " .. PB.kb(n)) or nil
        end)
        app:job(function(http)
            if lfs.attributes(app:downloadDir(), "mode") ~= "directory" then lfs.mkdir(app:downloadDir()) end
            if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
            http:request{ url = url, method = "GET", path = path .. ".part", max_bytes = PB.MAX_PLAIN,
                allow_http = allow_http, headers = { Accept = "application/octet-stream, */*" } }
            local f = assert(io.open(path .. ".part", "rb"))
            local magic = f:read(2)
            f:close()
            if magic ~= "\31\139" then
                os.remove(path .. ".part")
                error("The link is not a Mihon backup (expected a .tachibk file)", 0)
            end
            os.rename(path .. ".part", path)
            return path
        end, function(saved)
            self:unwatch()
            self.log, self.busy = {}, false
            self:restore(saved)
        end, fail, { timeout = 300 })
    end, { declined = function() fail("Wi-Fi is off.") end })
end

-- The file being downloaded tells how far it is; shown in the top bar.
function BackupScreen:watch(fn)
    local mark = {}
    self.watching = mark
    local function tick()
        if self.watching ~= mark or self.closed then return end
        local text = fn()
        if text and text ~= self.status then
            self.status = text
            if not self.hidden_by_push then self:refresh() end
        end
        UIManager:scheduleIn(2, tick)
    end
    UIManager:scheduleIn(1, tick)
end
function BackupScreen:unwatch() self.watching = nil end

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
        -- Logins the backup carries (only with "private settings" in Mihon).
        local CI = dofile(app.HERE .. "configimport.lua")
        local config, notes, info = CI.fromMihonPreferences(Backup.preferences(backup))
        result.trackers, result.tracker_notes, result.private_prefs = config.trackers, notes, info.private
        result.syncyomi = config.syncyomi
        local linked = 0
        for _, e in pairs(result.library or {}) do
            if type(e.trackers) == "table" and next(e.trackers) then linked = linked + 1 end
        end
        result.tracked_manga = linked
        local names = {}
        for _, s in ipairs(backup.backupSources or {}) do names[tostring(s.sourceId)] = s.name end
        result.source_names = names
        return result
    end, function(result)
        local added, updated = self:merge(result)
        app:rememberSourceNamesFrom(result.source_names)
        self:say(string.format("Added %d manga, merged %d existing.", added, updated))
        self:applyTrackers(result)
        self:applySyncyomi(result)
        local unknown = result.unknown_sources or {}
        local names, merged = {}, false
        for id, info in pairs(unknown) do
            local sid = tostring(type(info) == "table" and info.id or id)
            local nm = type(info) == "table" and info.name or nil
            if app:isMergedSource("mihon:" .. sid, { source_name = nm }) then
                merged = true
            else
                local count = type(info) == "table" and info.count
                local shown = (nm and nm ~= "" and not nm:match("^%-?%d+$") and nm) or app:sourceName("mihon:" .. sid, true)
                names[#names + 1] = "• " .. shown .. (count and (" (" .. count .. " manga)") or "")
            end
        end
        table.sort(names)
        if #names > 0 then
            self:say("\n" .. #names .. (#names == 1 and " source is" or " sources are") .. " not installed:\n" ..
                table.concat(names, "\n"))
        end
        if merged then
            self:say("\n\"Merged source\" is Mihon's way to join several entries; it needs no extension.")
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

-- Tracker logins of the backup: set for the trackers not logged in yet (an
-- existing login is never replaced). Without logins but with tracked manga,
-- one line says where to log in.
function BackupScreen:applyTrackers(result)
    local app = self.app
    local CI = dofile(app.HERE .. "configimport.lua")
    local creds = app.settings:readSetting("trackers") or {}
    local names, changed = {}, false
    for _, id in ipairs(CI.TRACKER_ORDER) do
        local login = (result.trackers or {})[id]
        if login and not creds[id] then
            creds[id] = login
            names[#names + 1] = CI.TRACKER_NAMES[id]
            changed = true
        end
    end
    if changed then
        app.settings:saveSetting("trackers", creds)
        app:saveSettings()
        self:say("Logged in: " .. table.concat(names, ", "))
    end
    if (result.tracked_manga or 0) > 0 and not changed then
        local any = false
        for _, v in pairs(creds) do if type(v) == "table" and v.token then any = true end end
        if not any then self:say("Trackers: log in under Tracking.") end
    end
end

-- The SyncYomi server of the backup (the phone's app settings carry its
-- address and key): set only when this device has none, never replaced.
function BackupScreen:applySyncyomi(result)
    local sy = result.syncyomi
    if type(sy) ~= "table" or not sy.url then return end
    local app = self.app
    local cur = app.settings:readSetting("syncyomi") or {}
    if cur.url and cur.url ~= "" then return end
    local cfg = {}
    for k, v in pairs(cur) do cfg[k] = v end
    cfg.url, cfg.api_key = sy.url, sy.api_key or cur.api_key
    app.settings:saveSetting("syncyomi", cfg)
    app:saveSettings()
    self:say("SyncYomi server set from the backup" .. (cfg.api_key and " (with its API key)." or "."))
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
-- server does not run yet are offered on a page (ui/ext_install.lua): a
-- checkbox each, all checked, with the number of manga that need it; the
-- extensions the server's repos lack are listed with their manga count.
-- Installing puts the checked ones on the server one after another; what is
-- left is installed on demand when such a manga is opened
-- (App:installSuwayomiSource). Only when already online: a restore from a
-- file never brings Wi-Fi up. `next` runs when this step is over.
function BackupScreen:offerExtensions(next)
    local app = self.app
    local wanted = {}
    for sid, w in pairs(self.restored_sources or {}) do
        -- Without the source's name there is nothing to look for.
        if not app.sources["suwayomi:" .. sid] and type(w.name) == "string" and w.name ~= ""
            and not app:isMergedSource("suwayomi:" .. sid, { source_name = w.name }) then
            wanted[#wanted + 1] = w
        end
    end
    local counts = {}
    for _, w in ipairs(wanted) do counts[w.id] = w.count or 0 end
    self.restored_sources = nil
    local cfg = app:suwayomiConfig()
    if #wanted == 0 or not (cfg and cfg.url) then return next() end
    if not app:isOnline() then
        self:say("\nExtensions are installed when you open a manga that needs one, with Wi-Fi on.")
        return next()
    end
    self.status = "Checking extensions…"
    if not self.closed then self:refresh() end
    app:job(function(http)
        local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
        return Suwayomi.new(http, cfg):missingExtensions(wanted, http)
    end, function(r)
        self.status = nil
        local items, missing = {}, {}
        for _, e in ipairs(r.install or {}) do
            local n = 0
            for _, sid in ipairs(e.sources or {}) do n = n + (counts[sid] or 0) end
            items[#items + 1] = { name = e.name, count = n, pkg = e.pkg }
        end
        for _, u in ipairs(r.unknown or {}) do
            missing[#missing + 1] = { name = tostring(u.name or u.id), count = counts[u.id] or 0 }
        end
        table.sort(missing, function(a, b) return a.count > b.count end)
        if #items == 0 and #missing == 0 then return next() end
        self:showExtensionPicker(items, missing, cfg, next)
    end, function(err)
        self.status = nil
        self:say("\nCould not check the extensions these manga need:\n" .. tostring(err))
        next()
    end, { timeout = 120 })
end

function BackupScreen:showExtensionPicker(items, missing, cfg, next)
    local app = self.app
    local function reload(cb)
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
            cb()
        end, function() cb() end, { timeout = 120 })
    end
    if #items == 0 then
        -- Nothing to pick: only what the server lacks is told.
        self:say("\nNot on the server:")
        for _, u in ipairs(missing) do self:say("• " .. u.name .. " (" .. u.count .. " manga)") end
        return next()
    end
    self.ext_prompt = app:open("ext_install", {
        title = "Install extensions",
        items = items, missing = missing,
        intro = "The backup's manga need these extensions.",
        install = function(item, cb)
            app:job(function(http)
                local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
                Suwayomi.new(http, cfg):installExtension(item.pkg, http)
                return true
            end, function() cb(nil) end, function(err) cb(err) end, { timeout = 300 })
        end,
        finish = reload,
        on_finish = function(installed, failed)
            self.ext_prompt = nil
            if installed == 0 and #failed == 0 then
                self:say("\nExtensions not installed. Each one is installed when you open a manga that needs it.")
            else
                self:say("\nInstalled " .. installed .. (installed == 1 and " extension." or " extensions."))
                if #failed > 0 then self:say("Could not install:\n• " .. table.concat(failed, "\n• ")) end
            end
            next()
        end,
    })
end

function BackupScreen:offerRepos(stores)
    local app = self.app
    local n = #stores
    if n == 0 then return self:finishRestore() end
    local cfg, shared = app:suwayomiConfig()
    if not (cfg and cfg.url) then
        return self:finishRestore()
    end
    if shared then
        -- The same server for everybody: nothing is added to it.
        return self:finishRestore()
    end
    if not app:isOnline() then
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
    self:say("Reading " .. tostring(source.path))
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
    run()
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
