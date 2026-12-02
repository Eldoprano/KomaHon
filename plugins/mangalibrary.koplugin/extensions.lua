-- Extension manager (Mihon's Browse → Extensions).
--
-- Every source is a Mihon extension running on a Suwayomi server: the
-- reader's own, or the KomaHon server until they set one (Suwayomi.config).
-- Installing, updating and removing an extension happens on that server;
-- nothing is downloaded to the e-reader. This module keeps the lists the
-- server gave (sources, installed extensions, repos) in the settings, so
-- Browse works offline, and turns the cached sources into source adapters.
--
-- The KomaHon server is the same for everybody (Extensions:shared()): there
-- extensions can be installed and updated, but not removed, and its repos
-- cannot be changed.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local logger = require("logger")
local Suwayomi = dofile(HERE .. "suwayomi.lua")

local Extensions = {}
Extensions.__index = Extensions
Extensions.CHECK_INTERVAL = 12 * 3600

function Extensions.new(app)
    return setmetatable({ app = app }, Extensions)
end

local function settings(self) return self.app.settings end
local function save(self) settings(self):flush() end
-- The Suwayomi server in use (the reader's own, else the KomaHon server).
local function suwa_cfg(self) return Suwayomi.config(settings(self)) end
local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) end

--- True on the KomaHon server, which is the same for everybody: its repos
-- and installed extensions are not the reader's to change.
function Extensions:shared()
    local _, shared = suwa_cfg(self)
    return shared
end

-- Loading ----------------------------------------------------------------------

-- Source adapters from the cached source list (no network at startup).
-- Called by App:loadSources.
function Extensions:registerSources()
    self:invalidate()
    local cfg = suwa_cfg(self)
    local cached = settings(self):readSetting("suwayomi_sources")
    if not (cfg and cfg.url and type(cached) == "table" and #cached > 0) then return end
    local ok, client = pcall(Suwayomi.new, self.app.http_direct, cfg)
    if not ok then
        self.app.source_errors[#self.app.source_errors + 1] = "Suwayomi server: " .. tostring(client)
        logger.warn("mangalibrary: Suwayomi server setting is not usable", client)
        return
    end
    for _, src in ipairs(cached) do
        local made, source = pcall(client.makeSource, client, src)
        if made and source then
            source.origin = "suwayomi"
            self.app:registerSource(source, "suwayomi")
        end
    end
end

-- Listing ----------------------------------------------------------------------

function Extensions:invalidate() self._update_count = nil end

-- Rows for the Extensions tab: { id, name, lang, version, nsfw, installed,
-- has_update, origin = "suwayomi", suwayomi = the server's extension entry }.
function Extensions:list()
    local rows = {}
    for _, item in ipairs(self:suwayomiExtensions()) do
        rows[#rows + 1] = { id = "suwayomi-ext:" .. tostring(item.pkgName or item.name), name = item.name,
            lang = item.lang, version = item.versionName or item.version, nsfw = item.nsfw or item.isNsfw,
            installed = item.installed or item.isInstalled, has_update = (item.has_update or item.hasUpdate) and true or false,
            origin = "suwayomi", suwayomi = item }
    end
    table.sort(rows, function(a, b)
        if (a.installed and true or false) ~= (b.installed and true or false) then return a.installed and true or false end
        if (a.lang or "") ~= (b.lang or "") then return (a.lang or "") < (b.lang or "") end
        return (a.name or ""):lower() < (b.name or ""):lower()
    end)
    return rows
end

-- The Suwayomi catalogue has ~1700 extensions: a full copy in the settings
-- file (rewritten on every save) is far too slow on an e-reader. Only the
-- installed ones and their updates are stored; the full list lives in
-- memory until KOReader restarts (Browse → Extensions → refresh fetches it).
local SUWA_ALL = "mangalibrary.suwayomi_extensions_all"
local SUWA_FIELDS = { "pkgName", "pkg", "name", "lang", "version", "version_code", "installed", "has_update",
    "obsolete", "nsfw", "content_warning", "icon_url", "repo" }

function Extensions:storeSuwayomiExtensions(list)
    if type(list) ~= "table" then return end
    package.loaded[SUWA_ALL] = list
    local slim = {}
    for _, e in ipairs(list) do
        if e.installed or e.has_update or e.isInstalled then
            local row = {}
            for _, k in ipairs(SUWA_FIELDS) do row[k] = e[k] end
            slim[#slim + 1] = row
        end
    end
    settings(self):saveSetting("suwayomi_extensions", slim)
end

function Extensions:suwayomiExtensions()
    local all = package.loaded[SUWA_ALL]
    if type(all) == "table" and suwa_cfg(self) then return all end
    return settings(self):readSetting("suwayomi_extensions") or {}
end

-- Mihon extension repos of the Suwayomi server ({ {url=, name=} }), as last
-- read from the server (setting suwayomi_repos). Before the first read the
-- list is guessed from the extensions' repo field; `known` is false then.
-- Returns list, known.
function Extensions:suwayomiRepos()
    if not suwa_cfg(self) then return {}, true end
    local stored = settings(self):readSetting("suwayomi_repos")
    if type(stored) == "table" then return stored, true end
    local list, seen = {}, {}
    for _, e in ipairs(self:suwayomiExtensions()) do
        local url = type(e.repo) == "string" and e.repo:match("^https?://") and e.repo
        if url and not seen[url] then seen[url] = true; list[#list + 1] = { url = url } end
    end
    return list, false
end

function Extensions:storeSuwayomiRepos(detail)
    if type(detail) ~= "table" then return end
    local list = {}
    for _, r in ipairs(detail) do
        if type(r) == "table" and type(r.url) == "string" then
            list[#list + 1] = { url = r.url, name = type(r.name) == "string" and r.name ~= "" and r.name or nil }
        end
    end
    settings(self):saveSetting("suwayomi_repos", list)
end

-- Read the repo list from the Suwayomi server (background job).
-- cb(err, list).
function Extensions:refreshSuwayomiRepos(cb)
    local cfg = suwa_cfg(self)
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    self.app:job(function(http)
        local _, detail = Suwayomi.new(http, cfg):repos(http)
        return { repos = detail }
    end, function(result)
        self:storeSuwayomiRepos(result.repos)
        save(self)
        if cb then cb(nil, (self:suwayomiRepos())) end
    end, function(err)
        if cb then cb(err) end
    end, { timeout = 60 })
end

-- Add a Mihon repo (index URL) to the Suwayomi server, then reload its
-- extensions and the repo list. cb(err, result) with result = { added, failed }
-- as Suwayomi:addMissingRepos returns it (already there: both empty).
function Extensions:addSuwayomiRepo(url, cb)
    local cfg = suwa_cfg(self)
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    if cfg.shared then if cb then cb(Suwayomi.SHARED_NOTE) end return end
    url = trim(url)
    if not url:match("^https://[^/]+") then
        if cb then cb("A Mihon repo address starts with https://") end
        return
    end
    self.app:job(function(http)
        local client = Suwayomi.new(http, cfg)
        local r = client:addMissingRepos({ { url = url } }, http)
        local _, detail = client:repos(http)
        return { added = r.added, failed = r.failed, ext = r.ext, src = r.src, repos = detail }
    end, function(result)
        self:storeSuwayomiRepos(result.repos)
        if result.ext then self:storeSuwayomiExtensions(result.ext) end
        if result.src then settings(self):saveSetting("suwayomi_sources", result.src) end
        save(self)
        if result.ext or result.src then self.app:loadSources() end
        self:invalidate()
        if cb then cb(nil, result) end
    end, function(err)
        if cb then cb(err) end
    end, { timeout = 120 })
end

-- Which extension provides a source -------------------------------------------

-- A name as comparable text: no "Tachiyomi:" prefix, no "(en)" suffix, only
-- letters and digits, lower case.
function Extensions.norm(s)
    s = tostring(s or ""):lower():gsub("^%s*tachiyomi:%s*", ""):gsub("%s*%b()", "")
    return (s:gsub("[^%w]", ""))
end

--- The extension of the server (not installed yet) that provides a source
-- known by info = { id = Mihon's source id (digits) or nil, name =, lang = }.
-- The name (of the source or of the extension) has to match; of several
-- (one per language) the one whose language gives exactly this source id
-- wins (Mihon's id is a hash of name, language and version), then the
-- source's language, then "all". Returns the row of list(), or nil.
function Extensions:providerFor(info)
    local want = Extensions.norm(info and info.name)
    if want == "" then return nil end
    local lang = info.lang
    local best, best_rank
    for _, row in ipairs(self:list()) do
        if not row.installed then
            local have = Extensions.norm(row.name)
            local rank = (have == want) and 20
                or (#want >= 4 and #have >= 4 and (have:find(want, 1, true) or want:find(have, 1, true))) and 30 or nil
            if rank then
                local id_match = false
                if info.id and row.lang and row.lang ~= "all" then
                    local ok, Backup = pcall(dofile, HERE .. "backup.lua")
                    local made, id = false, nil
                    if ok then made, id = pcall(Backup.sourceId, tostring(info.name), row.lang, 1) end
                    id_match = made and id == tostring(info.id)
                end
                if id_match then rank = rank - 10
                elseif lang and lang ~= "" and row.lang ~= lang and row.lang ~= "all" then rank = nil
                else rank = rank + ((row.lang == lang) and 0 or (row.lang == "all") and 1 or 2) end
                if rank and (not best_rank or rank < best_rank) then best, best_rank = row, rank end
            end
        end
    end
    return best
end

--- The installed source (id in `sources`, app.sources) that now provides a
-- gone Mihon source: "suwayomi:<mihon id>", else one of the same name and
-- language. Returns its id or nil.
function Extensions:findSource(sources, mihon_id, info)
    local direct = "suwayomi:" .. tostring(mihon_id)
    if sources[direct] then return direct end
    local want = Extensions.norm(info and info.name)
    if want == "" then return nil end
    for id, source in pairs(sources) do
        if not source.alias_of and Extensions.norm(source.name) == want
            and (not info.lang or info.lang == "" or source.lang == info.lang or source.lang == "all") then
            return id
        end
    end
    return nil
end

--- Number of installed extensions with an update (cached until the next
-- refresh, install or source reload). Cheap enough for every repaint.
function Extensions:updateCount()
    if self._update_count then return self._update_count end
    local n = 0
    local ok, rows = pcall(self.list, self)
    for _, row in ipairs(ok and rows or {}) do
        if row.has_update and row.installed then n = n + 1 end
    end
    self._update_count = n
    return n
end

function Extensions:updates()
    local list = {}
    for _, row in ipairs(self:list()) do
        if row.has_update and row.installed then list[#list + 1] = row end
    end
    return list
end

-- Network ----------------------------------------------------------------------

function Extensions:isOnline()
    if self.app.isOnline then return self.app:isOnline() end
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    return ok and NetworkMgr:isOnline() or false
end

function Extensions:lastChecked()
    return settings(self):readSetting("repo_index_checked")
end

-- Read the extension list (the server reloads its repos' indexes), the
-- sources and the repos from the server. cb(err).
function Extensions:refresh(cb)
    local cfg = suwa_cfg(self)
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    self.app:job(function(http)
        local client = Suwayomi.new(http, cfg)
        local out = { ext = client:extensions(), src = client:sources() }
        local ok, _, detail = pcall(client.repos, client, http)
        if ok then out.repos = detail end
        return out
    end, function(result)
        self:storeSuwayomiExtensions(result.ext)
        settings(self):saveSetting("suwayomi_sources", result.src)
        if result.repos then self:storeSuwayomiRepos(result.repos) end
        settings(self):saveSetting("repo_index_checked", os.time())
        save(self)
        self.app:loadSources()
        self:invalidate()
        if cb then cb(nil) end
    end, function(err)
        -- Do not retry on every Browse visit when the server is down.
        settings(self):saveSetting("repo_index_checked", os.time())
        save(self)
        if cb then cb(err) end
    end, { timeout = 90 })
end

--- Reload the lists when due. Automatic checks (no opts.force) run at most
-- every CHECK_INTERVAL and only when already online: they never bring Wi-Fi
-- up. cb(err, update_count, nil, checked). Returns true when a network
-- check was started.
function Extensions:checkUpdates(cb, opts)
    opts = opts or {}
    local function finish(err, checked)
        self:invalidate()
        if cb then cb(err, self:updateCount(), nil, checked) end
    end
    if not suwa_cfg(self) then finish(nil, false); return false end
    if not opts.force then
        local last = tonumber(self:lastChecked()) or 0
        local age = os.time() - last
        if age >= 0 and age < Extensions.CHECK_INTERVAL then finish(nil, false); return false end
        if not self:isOnline() then finish(nil, false); return false end
    end
    if self.checking then finish(nil, false); return false end
    self.checking = true
    self:refresh(function(err)
        self.checking = false
        finish(err, true)
    end)
    return true
end

--- "Check for updates": the Mihon extensions run on the Suwayomi server, so
-- the server updates them (Suwayomi:updateExtensions) and the fresh
-- extension and source lists are stored here. cb(err, result) with
-- result = { updated = { names }, failed = { "name: why" } }.
function Extensions:updateOnServer(cb)
    local cfg = suwa_cfg(self)
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    if self.checking then if cb then cb("A check is already running") end return end
    self.checking = true
    self.app:job(function(http)
        local client = Suwayomi.new(http, cfg)
        local out = client:updateExtensions(http)
        local ok, _, detail = pcall(client.repos, client, http)
        if ok then out.repos = detail end
        return out
    end, function(result)
        self.checking = false
        self:storeSuwayomiExtensions(result.ext)
        settings(self):saveSetting("suwayomi_sources", result.src)
        if result.repos then self:storeSuwayomiRepos(result.repos) end
        settings(self):saveSetting("repo_index_checked", os.time())
        save(self)
        self.app:loadSources()
        self:invalidate()
        if cb then cb(nil, { updated = result.updated or {}, failed = result.failed or {} }) end
    end, function(err)
        self.checking = false
        if cb then cb(err) end
    end, { timeout = 600 })
end

-- Install / update / uninstall ---------------------------------------------------

function Extensions:install(row, cb)
    return self:suwayomiAction(row, row.installed and (row.has_update and "update" or "uninstall") or "install", cb)
end

function Extensions:uninstall(row, cb)
    return self:suwayomiAction(row, "uninstall", cb)
end

function Extensions:suwayomiAction(row, action, cb)
    local cfg = suwa_cfg(self)
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    if cfg.shared and action == "uninstall" then
        if cb then cb("Extensions stay installed on the " .. Suwayomi.SHARED_NAME) end
        return
    end
    local pkg = row.suwayomi and (row.suwayomi.pkgName or row.suwayomi.pkg_name)
    self.app:job(function(http)
        local client = Suwayomi.new(http, cfg)
        if action == "install" then client:installExtension(pkg)
        elseif action == "update" then client:updateExtension(pkg)
        else client:uninstallExtension(pkg) end
        return { ext = client:extensions(), src = client:sources() }
    end, function(result)
        self:storeSuwayomiExtensions(result.ext)
        settings(self):saveSetting("suwayomi_sources", result.src)
        save(self)
        self.app:loadSources()
        self:invalidate()
        if cb then cb() end
    end, function(err)
        logger.warn("mangalibrary suwayomi", action, err)
        if cb then cb(err) end
    end, { timeout = 180 })
end

return Extensions
