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
Extensions.CHECK_INTERVAL = 3600 -- the list is read when Browse opens, at most this often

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

--- True on the reader's own server with a login (they own it): extensions
-- can really be uninstalled there. Elsewhere they are only hidden from the
-- reader's lists (App:setExtensionHidden).
function Extensions:owner()
    local cfg, shared = suwa_cfg(self)
    if not cfg or shared then return false end
    return (cfg.auth_mode or (cfg.username and "basic" or "none")) ~= "none"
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

function Extensions:invalidate()
    self._update_count = nil
    self._providers = nil
    self._names = nil
end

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
-- installed ones and their updates are stored there. The full list is kept
-- in memory and in a cache file of its own (written only when the server
-- sent a new list, read the first time something needs it), so the
-- Extensions tab and "Get source" have it after a restart and offline.
local SUWA_ALL = "mangalibrary.suwayomi_extensions_all"
local SUWA_FIELDS = { "pkgName", "pkg", "name", "lang", "version", "version_code", "installed", "has_update",
    "obsolete", "nsfw", "content_warning", "icon_url", "repo" }

local function slim_row(e)
    local row = {}
    for _, k in ipairs(SUWA_FIELDS) do row[k] = e[k] end
    return row
end

--- Where the full extension list is cached (Extensions.cache_path wins: tests).
function Extensions:cachePath()
    if self.cache_path then return self.cache_path end
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok then return nil end
    return DataStorage:getDataDir() .. "/cache/mangalibrary-extensions.bin"
end

local function write_cache(self, list)
    local path = self:cachePath()
    local cfg = suwa_cfg(self)
    if not (path and cfg and cfg.url) then return end
    local rows = {}
    for i, e in ipairs(list) do rows[i] = slim_row(e) end
    -- The settings name the file's contents: a file left from other
    -- settings (a reset, another device's copy, a test) is not used.
    local stamp = tostring(os.time()) .. "-" .. tostring(math.random(1, 1e9))
    local ok, data = pcall(function()
        return require("string.buffer").encode({ url = cfg.url, stamp = stamp, list = rows })
    end)
    if not ok then return end
    settings(self):saveSetting("suwayomi_extensions_cache", stamp)
    local dir = path:match("^(.*)/[^/]+$")
    if dir then pcall(function() require("libs/libkoreader-lfs").mkdir(dir) end) end
    local f = io.open(path .. ".part", "wb")
    if not f then return end
    local written = f:write(data)
    f:close()
    if written then os.rename(path .. ".part", path) else os.remove(path .. ".part") end
end

-- The cached full list of this server, or nil. Read once per process.
local function read_cache(self)
    local cfg = suwa_cfg(self)
    local path = self:cachePath()
    if not (path and cfg and cfg.url) then return nil end
    if self._cache_read == cfg.url then return nil end
    self._cache_read = cfg.url
    local stamp = settings(self):readSetting("suwayomi_extensions_cache")
    if type(stamp) ~= "string" then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    local ok, t = pcall(function() return require("string.buffer").decode(data) end)
    if ok and type(t) == "table" and t.url == cfg.url and t.stamp == stamp and type(t.list) == "table" then
        return t.list
    end
    return nil
end

function Extensions:dropCache()
    package.loaded[SUWA_ALL] = nil
    self._cache_read = nil
    local path = self:cachePath()
    if path then os.remove(path) end
    settings(self):delSetting("suwayomi_extensions_cache")
    self:invalidate()
end

function Extensions:storeSuwayomiExtensions(list)
    if type(list) ~= "table" then return end
    package.loaded[SUWA_ALL] = list
    local slim = {}
    for _, e in ipairs(list) do
        if e.installed or e.has_update or e.isInstalled then slim[#slim + 1] = slim_row(e) end
    end
    settings(self):saveSetting("suwayomi_extensions", slim)
    write_cache(self, list)
    self._names = nil
    if self.app.rememberSourceNames then pcall(self.app.rememberSourceNames, self.app) end
end

function Extensions:suwayomiExtensions()
    if not suwa_cfg(self) then return settings(self):readSetting("suwayomi_extensions") or {} end
    local all = package.loaded[SUWA_ALL]
    if type(all) == "table" then return all end
    all = read_cache(self)
    if all then
        -- What the settings say about installed ones is newer than the cache.
        local now = {}
        for _, e in ipairs(settings(self):readSetting("suwayomi_extensions") or {}) do
            if e.pkgName or e.pkg then now[e.pkgName or e.pkg] = e end
        end
        for i, e in ipairs(all) do
            local pkg = e.pkgName or e.pkg
            if pkg and now[pkg] then all[i] = now[pkg]
            elseif e.installed or e.has_update then
                e.installed, e.has_update = false, false
            end
        end
        package.loaded[SUWA_ALL] = all
        return all
    end
    return settings(self):readSetting("suwayomi_extensions") or {}
end

--- True when every extension of the server is known here (not only the
-- installed ones the settings keep).
function Extensions:hasFullList()
    if not suwa_cfg(self) then return true end
    if type(package.loaded[SUWA_ALL]) == "table" then return true end
    for _, e in ipairs(self:suwayomiExtensions()) do
        if not (e.installed or e.isInstalled) then return true end
    end
    local ok, rows = pcall(self.list, self)
    for _, row in ipairs(ok and rows or {}) do
        if not row.installed then return true end
    end
    return false
end

--- Read every extension (and the sources) from the server, without asking it
-- to reload its repositories (fast). cb(err).
function Extensions:loadList(cb)
    local cfg = suwa_cfg(self)
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    if self.loading_list then
        table.insert(self.loading_list, cb or function() end)
        return
    end
    self.loading_list = { cb or function() end }
    local function done(err)
        local waiting = self.loading_list or {}
        self.loading_list = nil
        for _, fn in ipairs(waiting) do fn(err) end
    end
    self.app:job(function(http)
        local client = Suwayomi.new(http, cfg)
        local ext = client:extensions({ cached = true }, http)
        if #ext == 0 then ext = client:extensions(nil, http) end
        return { ext = ext, src = client:sources(nil, http) }
    end, function(result)
        self:storeSuwayomiExtensions(result.ext)
        if type(result.src) == "table" then settings(self):saveSetting("suwayomi_sources", result.src) end
        save(self)
        self.app:loadSources()
        self:invalidate()
        done(nil)
    end, function(err)
        done(err)
    end, { timeout = 90 })
end

--- The full list, loaded when it is not here yet: at once when already
-- online; opts.ask brings Wi-Fi up first (an explicit request). cb(err,
-- loaded) with loaded = true when the server was asked now.
function Extensions:ensureList(cb, opts)
    cb = cb or function() end
    if self:hasFullList() then return cb(nil, false) end
    local function go() self:loadList(function(err) cb(err, err == nil) end) end
    if self:isOnline() then return go() end
    if opts and opts.ask and self.app.online then return self.app:online(go) end
    cb("offline", false)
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
    -- Asked on every repaint of a manga page: remembered until the lists change.
    local key = tostring(info.id) .. "\0" .. want .. "\0" .. tostring(info.lang)
    self._providers = self._providers or {}
    local hit = self._providers[key]
    if hit ~= nil then
        if hit and not hit.installed then return hit end
        if not hit then return nil end
    end
    local found = self:_providerFor(info, want)
    self._providers[key] = found or false
    return found
end

function Extensions:_providerFor(info, want)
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

-- Languages tried for a multi-language extension ("all"): each of its
-- sources has its own language, which is part of the id.
Extensions.ALL_LANGS = { "all", "en", "ja", "ko", "zh", "zh-Hans", "zh-Hant", "es", "es-419", "pt-BR", "pt", "fr", "de",
    "it", "ru", "id", "vi", "tr", "ar", "pl", "th", "uk", "other" }

--- The extension behind a Mihon source id (digits), found by the id itself:
-- Mihon's id is md5(lower(name) .. "/" .. lang .. "/1"), so each extension
-- of the server's list is tried with its language. Returns
-- { name =, lang =, pkg = } or nil. One pass over the list answers for every
-- library source that is not installed; remembered until the list changes.
function Extensions:nameForId(mihon_id)
    mihon_id = tostring(mihon_id or "")
    if not mihon_id:match("^%-?%d+$") then return nil end
    self._names = self._names or {}
    local hit = self._names[mihon_id]
    if hit ~= nil then return hit or nil end
    local wanted, left = { [mihon_id] = true }, 1
    local sources = self.app.sources or {}
    for _, entry in pairs(self.app.library or {}) do
        local id = type(entry.source) == "string" and not sources[entry.source] and entry.source:match("^%a+:(%-?%d+)$")
        if id and not wanted[id] and self._names[id] == nil then wanted[id] = true; left = left + 1 end
    end
    for id in pairs(wanted) do self._names[id] = false end
    local ok, Backup = pcall(dofile, HERE .. "backup.lua")
    if not ok then return nil end
    for _, e in ipairs(self:suwayomiExtensions()) do
        local name = e.name
        if type(name) == "string" and name ~= "" then
            local langs = (e.lang and e.lang ~= "all") and { e.lang } or Extensions.ALL_LANGS
            for _, lang in ipairs(langs) do
                local made, id = pcall(Backup.sourceId, name, lang, 1)
                if made and wanted[id] and not self._names[id] then
                    self._names[id] = { name = name, lang = lang, pkg = e.pkgName or e.pkg }
                    left = left - 1
                end
            end
        end
        if left <= 0 then break end
    end
    return self._names[mihon_id] or nil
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
