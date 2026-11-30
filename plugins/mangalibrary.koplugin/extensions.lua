-- Extension manager (Mihon's Browse → Extensions).
--
-- Kinds of extensions:
--   * builtin sources (sources/*.lua) and bundled catalog sources
--     (catalog/*.lua, shipped with the plugin): "installing" a catalog source
--     enables it; nothing is downloaded.
--   * extension servers ("repos"): static web servers that publish an
--     index.json of Lua adapters with SHA-256 digests. Build one with
--     tools/build_extension_repo.py; see EXTENSION-SERVER.md. A server copy of
--     a bundled source with a higher version replaces the bundled copy (which
--     stays as the fallback when the downloaded file fails to load).
--   * Suwayomi: when a Suwayomi server is configured, genuine Mihon APK
--     extensions are installed on the server and its sources appear here.
--
-- Downloaded files keep the plugin layout under the install dir, so a catalog
-- adapter's `dofile(HERE .. "../sources/lib/x.lua")` finds its libraries:
--   <install>/catalog/<id>.lua, <install>/sources/<id>.lua, <install>/sources/lib/<x>.lua
-- Libraries a server did not provide are copied from the plugin's bundled
-- sources/lib/. Old-style single-file adapters still go to <install>/<id>.lua
-- (loaded by App:loadSources).
--
-- Index format (JSON array; an object with an "extensions" array also works):
--   { "id", "name", "lang", "version", "nsfw", "description",
--     "file": url or path relative to index.json, "sha256": "<hex>",
--     "path": "catalog/<id>.lua" | "sources/<id>.lua"   (optional, layout above),
--     "deps": [ { "path": "sources/lib/<x>.lua", "sha256": "<hex>" } ] }
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")

local Extensions = {}
Extensions.__index = Extensions
Extensions.CHECK_INTERVAL = 12 * 3600
Extensions.MAX_FILE = 2 * 1024 * 1024

function Extensions.new(app)
    return setmetatable({ app = app }, Extensions)
end

local function mkdirs(path)
    local acc = path:sub(1, 1) == "/" and "" or "."
    for part in path:gmatch("[^/]+") do
        acc = acc .. "/" .. part
        if lfs.attributes(acc, "mode") ~= "directory" then lfs.mkdir(acc) end
    end
end

function Extensions:installDir()
    local dir = DataStorage:getSettingsDir() .. "/mangalibrary-extensions"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end

local function settings(self) return self.app.settings end
local function save(self) settings(self):flush() end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function sha256_hex(data)
    -- ffi/sha2's sha256 already returns lowercase hex.
    return require("ffi/sha2").sha256(data):lower()
end
Extensions.sha256 = sha256_hex

local function trim(s) return (tostring(s or ""):match("^%s*(.-)%s*$")) end
local function hex64(s) return type(s) == "string" and #s == 64 and s:match("^%x+$") ~= nil end
local function safe_name(id) return (tostring(id):gsub("[^%w%._-]", "_")) end
local SOURCE_PATHS = { "^catalog/[%w_%-]+%.lua$", "^sources/[%w_%-]+%.lua$" }
local LIB_PATH = "^sources/lib/[%w_%-]+%.lua$"
local function source_path(p)
    if type(p) ~= "string" then return false end
    for _, pat in ipairs(SOURCE_PATHS) do if p:match(pat) then return true end end
    return false
end
local function lib_path(p) return type(p) == "string" and p:match(LIB_PATH) ~= nil end

-- Repositories ------------------------------------------------------------------

--- What the user typed -> index URL. A server root ("https://me.github.io/repo/")
-- gets "index.json" appended.
function Extensions.indexUrl(url)
    url = trim(url)
    if url == "" then return nil end
    if not url:match("^https?://") then url = "https://" .. url end
    if url:match("%.json$") or url:match("%.json[?#]") then return url end
    return (url:gsub("/+$", "")) .. "/index.json"
end

--- Resolve a file reference of an index against the index URL.
function Extensions.resolve(index_url, ref)
    if type(ref) ~= "string" or ref == "" or ref:find("..", 1, true) or ref:find("\\", 1, true) then return nil end
    if ref:match("^https?://") then return ref end
    if ref:match("^%a[%w+.-]*:") or ref:sub(1, 2) == "//" then return nil end
    if ref:sub(1, 1) == "/" then
        local origin = index_url:match("^(https?://[^/]+)")
        return origin and origin .. ref
    end
    local dir = index_url:gsub("[?#].*$", ""):match("^(https?://.*/)")
    return dir and dir .. ref
end

function Extensions:repoUrls()
    local list = {}
    for _, url in ipairs(settings(self):readSetting("extension_repos") or {}) do
        if type(url) == "string" and url ~= "" then list[#list + 1] = url end
    end
    return list
end

function Extensions:repos()
    local disabled = settings(self):readSetting("extension_repos_disabled") or {}
    local status = settings(self):readSetting("repo_index_status") or {}
    local rows = {}
    for _, url in ipairs(self:repoUrls()) do
        rows[#rows + 1] = { url = url, enabled = not disabled[url], status = status[url] }
    end
    return rows
end

function Extensions:activeRepos()
    local list = {}
    for _, r in ipairs(self:repos()) do if r.enabled then list[#list + 1] = r.url end end
    return list
end

local function store_repos(self, list, disabled)
    settings(self):saveSetting("extension_repos", list)
    if disabled then settings(self):saveSetting("extension_repos_disabled", disabled) end
    -- Force the next check: the set of servers changed.
    settings(self):saveSetting("repo_index_checked", nil)
    save(self)
end

--- Adds a server (normalized to its index URL). Returns the URL or nil, error.
function Extensions:addRepo(url)
    local index = Extensions.indexUrl(url)
    if not index or not index:match("^https?://[^/]+/") then return nil, "Enter an http(s) address." end
    local list = self:repoUrls()
    for _, u in ipairs(list) do if u == index then return index end end
    list[#list + 1] = index
    store_repos(self, list)
    return index
end

function Extensions:removeRepo(url)
    local list, disabled = {}, settings(self):readSetting("extension_repos_disabled") or {}
    for _, u in ipairs(self:repoUrls()) do if u ~= url then list[#list + 1] = u end end
    disabled[url] = nil
    local status = settings(self):readSetting("repo_index_status") or {}
    status[url] = nil
    settings(self):saveSetting("repo_index_status", status)
    -- Drop cached index items from that server.
    local kept = {}
    for _, item in ipairs(settings(self):readSetting("repo_index_cache") or {}) do
        if item.repo ~= url then kept[#kept + 1] = item end
    end
    settings(self):saveSetting("repo_index_cache", kept)
    store_repos(self, list, disabled)
    self:invalidate()
end

function Extensions:setRepoEnabled(url, enabled)
    local disabled = settings(self):readSetting("extension_repos_disabled") or {}
    disabled[url] = (not enabled) or nil
    store_repos(self, self:repoUrls(), disabled)
end

--- Enable only `url` (switch servers).
function Extensions:useOnlyRepo(url)
    local disabled = {}
    for _, u in ipairs(self:repoUrls()) do if u ~= url then disabled[u] = true end end
    store_repos(self, self:repoUrls(), disabled)
end

--- Validates an index document. Returns a list of normalized items (with
-- absolute `url`s) and a list of problems.
function Extensions.parseIndex(data, index_url)
    local list = type(data) == "table" and (type(data.extensions) == "table" and data.extensions or data) or nil
    if type(list) ~= "table" then return nil, { "not an extension index" } end
    local items, problems = {}, {}
    for n, raw in ipairs(list) do
        local function bad(why) problems[#problems + 1] = "item " .. n .. ": " .. why end
        if type(raw) ~= "table" or type(raw.id) ~= "string" or not raw.id:match("^[%w_%-%.]+$") then
            bad("invalid id")
        elseif not hex64(raw.sha256) then
            bad(raw.id .. ": invalid sha256")
        else
            local item = { id = raw.id, name = type(raw.name) == "string" and raw.name or raw.id,
                lang = type(raw.lang) == "string" and raw.lang or "en",
                version = tonumber(raw.version) or 1, nsfw = raw.nsfw == true,
                description = type(raw.description) == "string" and raw.description or nil,
                broken_reason = type(raw.broken_reason) == "string" and raw.broken_reason or nil,
                sha256 = raw.sha256:lower(), repo = index_url, deps = {} }
            item.url = Extensions.resolve(index_url, raw.file or raw.path)
            if source_path(raw.path) then item.path = raw.path end
            local ok = item.url ~= nil
            if not ok then bad(raw.id .. ": invalid file") end
            for _, d in ipairs(type(raw.deps) == "table" and raw.deps or {}) do
                if type(d) == "table" and lib_path(d.path) and hex64(d.sha256) and Extensions.resolve(index_url, d.file or d.path) then
                    item.deps[#item.deps + 1] = { path = d.path, sha256 = d.sha256:lower(),
                        url = Extensions.resolve(index_url, d.file or d.path) }
                else
                    ok = false
                    bad(raw.id .. ": invalid dependency")
                end
            end
            if #item.deps > 0 and not item.path then ok = false; bad(raw.id .. ": dependencies need a path") end
            if ok then items[#items + 1] = item end
        end
    end
    return items, problems
end

--- Best server item per id: highest version; on a tie the first server wins.
function Extensions:repoItems()
    local best = {}
    for _, item in ipairs(settings(self):readSetting("repo_index_cache") or {}) do
        local cur = best[item.id]
        if not cur or (item.version or 1) > (cur.version or 1) then best[item.id] = item end
    end
    return best
end

-- Installed state ---------------------------------------------------------------

function Extensions:enabledCatalog()
    return settings(self):readSetting("enabled_catalog") or {}
end

function Extensions:installedRepoVersion(id)
    local versions = settings(self):readSetting("repo_installed") or {}
    return versions[id]
end

-- id -> { path=, deps = { paths }, repo=, version=, sha256= } for files in the plugin layout.
function Extensions:repoMeta()
    return settings(self):readSetting("repo_installed_meta") or {}
end

-- Catalog metadata without executing every adapter when an index exists.
function Extensions:catalog()
    if self._catalog then return self._catalog end
    local list = {}
    local ok, index = pcall(dofile, HERE .. "catalog/index.lua")
    if ok and type(index) == "table" then
        for _, item in ipairs(index) do list[#list + 1] = item end
    elseif lfs.attributes(HERE .. "catalog", "mode") == "directory" then
        for file in lfs.dir(HERE .. "catalog") do
            if file:match("%.lua$") and file ~= "index.lua" then
                local loaded, source = pcall(dofile, HERE .. "catalog/" .. file)
                if loaded and type(source) == "table" and source.id then
                    list[#list + 1] = { file = file, id = source.id, name = source.name,
                        lang = source.lang or source.language, version = source.version,
                        nsfw = source.nsfw, description = source.description,
                        broken_reason = source.broken_reason }
                end
            end
        end
    end
    self._catalog = list
    return list
end

-- Library resolution for downloaded adapters ---------------------------------------

-- Libraries a file refers to: "../sources/lib/x.lua" (catalog), "lib/x.lua"
-- (sources), "x.lua" (a library loading a sibling).
local function lib_refs(code, kind)
    local refs = {}
    local pattern = kind == "catalog" and '"%.%./sources/lib/([%w_%-]+%.lua)"'
        or kind == "sources" and '"lib/([%w_%-]+%.lua)"' or '"([%w_%-]+%.lua)"'
    for name in (code or ""):gmatch(pattern) do refs[#refs + 1] = name end
    return refs
end

--- Make sure every library a downloaded adapter needs exists in the install
-- dir; missing ones are copied from the plugin's bundled sources/lib/.
-- Returns the list of copied library names.
function Extensions:ensureLibs(rel_path, code)
    local root = self:installDir()
    local kind = rel_path:match("^catalog/") and "catalog" or "sources"
    local lib_dir = root .. "/sources/lib/"
    local copied, seen = {}, {}
    local todo = lib_refs(code, kind)
    while #todo > 0 do
        local name = table.remove(todo)
        if not seen[name] then
            seen[name] = true
            local target = lib_dir .. name
            local have = read_file(target)
            if not have then
                local bundled = read_file(HERE .. "sources/lib/" .. name)
                if bundled then
                    mkdirs(lib_dir)
                    local f = io.open(target, "wb")
                    if f then f:write(bundled); f:close(); copied[#copied + 1] = name end
                    have = bundled
                end
            end
            for _, n in ipairs(lib_refs(have, "lib")) do
                if lfs.attributes(lib_dir .. n, "mode") == "file" or lfs.attributes(HERE .. "sources/lib/" .. n, "mode") == "file" then
                    todo[#todo + 1] = n
                end
            end
        end
    end
    return copied
end

function Extensions:loadRepoFile(meta)
    local path = self:installDir() .. "/" .. meta.path
    local code = read_file(path)
    if not code then return false, "file missing" end
    self:ensureLibs(meta.path, code)
    return pcall(dofile, path)
end

-- Loading ----------------------------------------------------------------------

local function describe(source)
    return { id = source.id, name = source.name, lang = source.lang or source.language, version = source.version or 1,
        nsfw = source.nsfw, description = source.description }
end

-- Load catalog adapters and downloaded copies into the app (called at the end
-- of App:loadSources, after builtin sources and single-file extensions).
function Extensions:registerRemoteSources()
    local app = self.app
    self:invalidate()
    app.source_errors = app.source_errors or {}
    self.builtin = {}
    for id, s in pairs(app.sources) do
        if s.origin == "builtin" then self.builtin[id] = describe(s) end
    end
    local repo_loaded = {}
    for id, meta in pairs(self:repoMeta()) do
        if type(meta) == "table" and source_path(meta.path) then
            local ok, src = self:loadRepoFile(meta)
            if ok and type(src) == "table" and src.id == id then
                repo_loaded[id] = src
            else
                app.source_errors[#app.source_errors + 1] = meta.path .. ": " .. tostring(ok and "not a source" or src)
                logger.warn("mangalibrary: downloaded extension failed to load", meta.path, src)
            end
        end
    end
    local function use_repo(src)
        src.origin, src.from_repo = "extension", true
        if not app:registerSource(src, "extension") then return false end
        if app.registerMihon then app:registerMihon(src) end
        return true
    end
    local function newer(src, version) return (tonumber(src.version) or 1) > (tonumber(version) or 1) end
    for id, b in pairs(self.builtin) do
        local r = repo_loaded[id]
        repo_loaded[id] = nil
        if r and newer(r, b.version) then use_repo(r) end
    end
    local enabled = self:enabledCatalog()
    for _, item in ipairs(self:catalog()) do
        local r = repo_loaded[item.id]
        repo_loaded[item.id] = nil
        local done = r and newer(r, item.version) and use_repo(r)
        if not done and (enabled[item.id] or r) and item.file then
            local ok, source = pcall(dofile, HERE .. "catalog/" .. item.file)
            done = ok and app:registerSource(source, "catalog")
            if not done then app.source_errors[#app.source_errors + 1] = item.file .. ": " .. tostring(source) end
        end
        if not done and r then use_repo(r) end
    end
    for _, r in pairs(repo_loaded) do use_repo(r) end
    -- Suwayomi sources from the cached list (no network at startup).
    local cfg = settings(self):readSetting("suwayomi")
    local cached = settings(self):readSetting("suwayomi_sources")
    if cfg and cfg.url and cached and #cached > 0 then
        local ok, Suwayomi = pcall(dofile, HERE .. "suwayomi.lua")
        if ok and type(Suwayomi) == "table" and Suwayomi.new then
            local client_ok, client = pcall(Suwayomi.new, self.app.http_direct, cfg)
            if client_ok and client then
                for _, src in ipairs(cached) do
                    local made, source = pcall(client.makeSource, client, src)
                    if made and source then
                        source.origin = "suwayomi"
                        self.app:registerSource(source, "suwayomi")
                    end
                end
            end
        end
    end
end

-- Listing ----------------------------------------------------------------------

function Extensions:invalidate() self._update_count = nil end

-- Unified listing for the Extensions tab. Rows: { id, name, lang, version,
-- nsfw, installed, origin = builtin|catalog|repo|extension|suwayomi,
-- has_update, update_version, repo_item, repo_installed, ... }.
function Extensions:list()
    local app = self.app
    local rows, by_id = {}, {}
    local repo = self:repoItems()
    local meta = self:repoMeta()
    local versions = settings(self):readSetting("repo_installed") or {}
    local enabled = self:enabledCatalog()
    local function add(row) rows[#rows + 1] = row; by_id[row.id] = row; return row end
    local function server_info(row, local_version)
        local item = repo[row.id]
        row.repo_item = item
        row.repo_installed = meta[row.id] ~= nil or versions[row.id] ~= nil
        local have = math.max(tonumber(local_version) or 0, tonumber(versions[row.id]) or 0)
        if item then row.server_version = item.version end
        if item and row.installed and (item.version or 1) > have then
            row.has_update, row.update_version = true, item.version
        end
        return row
    end
    for id, b in pairs(self.builtin or {}) do
        local active = app.sources[id]
        server_info(add({ id = id, name = b.name, lang = b.lang, version = active and active.version or b.version,
            bundled_version = b.version, nsfw = b.nsfw, description = b.description, installed = true,
            origin = "builtin", builtin = true }), b.version)
    end
    for _, item in ipairs(self:catalog()) do
        if not by_id[item.id] then
            local loaded = app.sources[item.id]
            local installed = (enabled[item.id] or meta[item.id] or versions[item.id]) and true or false
            server_info(add({ id = item.id, name = item.name, lang = item.lang,
                version = loaded and loaded.version or item.version or 1, bundled_version = item.version,
                nsfw = item.nsfw, description = item.description, installed = installed, origin = "catalog",
                broken_reason = item.broken_reason }), item.version)
        end
    end
    for id, item in pairs(repo) do
        if not by_id[id] then
            local installed = versions[id]
            server_info(add({ id = id, name = item.name, lang = item.lang, version = installed or item.version,
                nsfw = item.nsfw, description = item.description, broken_reason = item.broken_reason,
                origin = "repo", installed = installed ~= nil }), 0)
        end
    end
    -- Installed downloads whose server is gone, and old single-file adapters.
    for id, source in pairs(app.sources) do
        if source.origin == "extension" and not by_id[id] then
            add({ id = id, name = source.name, lang = source.lang, version = source.version or 1,
                nsfw = source.nsfw, description = source.description, installed = true,
                origin = meta[id] and "repo" or "extension", repo_installed = true })
        end
    end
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
    if type(all) == "table" and settings(self):readSetting("suwayomi") then return all end
    return settings(self):readSetting("suwayomi_extensions") or {}
end

-- Mihon extension repos of the Suwayomi server ({ {url=, name=} }), as last
-- read from the server (setting suwayomi_repos). Before the first read the
-- list is guessed from the extensions' repo field; `known` is false then.
-- Returns list, known.
function Extensions:suwayomiRepos()
    if not settings(self):readSetting("suwayomi") then return {}, true end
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
    local cfg = settings(self):readSetting("suwayomi")
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    self.app:job(function(http)
        local Suwayomi = dofile(HERE .. "suwayomi.lua")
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
    local cfg = settings(self):readSetting("suwayomi")
    if not (cfg and cfg.url) then if cb then cb("No Suwayomi server") end return end
    url = trim(url)
    if not url:match("^https://[^/]+") then
        if cb then cb("A Mihon repo address starts with https://") end
        return
    end
    self.app:job(function(http)
        local Suwayomi = dofile(HERE .. "suwayomi.lua")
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

function Extensions:setCatalogEnabled(id, value)
    local enabled = self:enabledCatalog()
    enabled[id] = value or nil
    settings(self):saveSetting("enabled_catalog", enabled)
    save(self)
    self.app:loadSources()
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

function Extensions:refreshRepos(cb)
    local repos = self:activeRepos()
    local cfg = settings(self):readSetting("suwayomi")
    local max = Extensions.MAX_FILE
    self.app:job(function(http)
        local HTTP = dofile(HERE .. "http.lua")
        local items, errors, status = {}, {}, {}
        for _, url in ipairs(repos) do
            local ok, data = pcall(function()
                return HTTP.decode_json(http:request{ url = url, allow_http = url:match("^http://") ~= nil,
                    max_bytes = 4 * max })
            end)
            local list, problems
            if ok then list, problems = Extensions.parseIndex(data, url) end
            if list then
                for _, item in ipairs(list) do items[#items + 1] = item end
                status[url] = { count = #list, checked = os.time(), problems = #problems > 0 and problems or nil }
                if #problems > 0 then errors[#errors + 1] = url .. ": " .. #problems .. " invalid item(s)" end
            else
                local msg = ok and table.concat(problems or {}, "; ") or tostring(data)
                status[url] = { error = msg, checked = os.time() }
                errors[#errors + 1] = url .. ": " .. msg
            end
        end
        local suwa_ext, suwa_src, suwa_repos
        if cfg and cfg.url then
            local ok, result = pcall(function()
                local Suwayomi = dofile(HERE .. "suwayomi.lua")
                local client = Suwayomi.new(http, cfg)
                local out = { ext = client:extensions(), src = client:sources() }
                local rok, _, detail = pcall(client.repos, client, http)
                if rok then out.repos = detail end
                return out
            end)
            if ok then suwa_ext, suwa_src, suwa_repos = result.ext, result.src, result.repos
            else errors[#errors + 1] = "Suwayomi: " .. tostring(result) end
        end
        return { items = items, errors = errors, status = status, suwa_ext = suwa_ext, suwa_src = suwa_src,
            suwa_repos = suwa_repos }
    end, function(result)
        settings(self):saveSetting("repo_index_cache", result.items)
        settings(self):saveSetting("repo_index_status", result.status)
        settings(self):saveSetting("repo_index_checked", os.time())
        if result.suwa_ext then self:storeSuwayomiExtensions(result.suwa_ext) end
        if result.suwa_src then settings(self):saveSetting("suwayomi_sources", result.suwa_src) end
        if result.suwa_repos then self:storeSuwayomiRepos(result.suwa_repos) end
        save(self)
        self.app:loadSources()
        self:invalidate()
        if cb then cb(nil, result.errors) end
    end, function(err)
        -- Do not retry on every Browse visit when a server is down.
        settings(self):saveSetting("repo_index_checked", os.time())
        save(self)
        if cb then cb(err) end
    end, { timeout = 90 })
end

--- Refresh server indexes when due. Automatic checks (no opts.force) run at
-- most every CHECK_INTERVAL and only when already online: they never bring
-- Wi-Fi up. cb(err, update_count, errors, checked). Returns true when a
-- network check was started.
function Extensions:checkUpdates(cb, opts)
    opts = opts or {}
    local function finish(err, errors, checked)
        self:invalidate()
        if cb then cb(err, self:updateCount(), errors, checked) end
    end
    local cfg = settings(self):readSetting("suwayomi")
    if #self:activeRepos() == 0 and not (cfg and cfg.url) then finish(nil, nil, false); return false end
    if not opts.force then
        local last = tonumber(self:lastChecked()) or 0
        local age = os.time() - last
        if age >= 0 and age < Extensions.CHECK_INTERVAL then finish(nil, nil, false); return false end
        if not self:isOnline() then finish(nil, nil, false); return false end
    end
    if self.checking then finish(nil, nil, false); return false end
    self.checking = true
    self:refreshRepos(function(err, errors)
        self.checking = false
        finish(err, errors, true)
    end)
    return true
end

-- Install / update / uninstall ---------------------------------------------------

-- Downloads and verifies the files of a server item (in the job), returning
-- { [rel_path] = code } for the files that changed. Runs in the background job.
local function fetch_item(http, item, root)
    local function get(url, digest, what)
        local code = http:request{ url = url, allow_http = url:match("^http://") ~= nil, max_bytes = Extensions.MAX_FILE }
        assert(type(code) == "string", what .. ": empty download")
        assert(sha256_hex(code) == digest, "Checksum mismatch for " .. what .. "; nothing was installed")
        assert(loadstring(code), what .. " is not valid Lua")
        return code
    end
    local files = {}
    local main_rel = item.path or (safe_name(item.id) .. ".lua")
    files[main_rel] = get(item.url, item.sha256, main_rel)
    for _, dep in ipairs(item.deps or {}) do
        local current = read_file(root .. "/" .. dep.path)
        if not current or sha256_hex(current) ~= dep.sha256 then
            files[dep.path] = get(dep.url, dep.sha256, dep.path)
        end
    end
    return files
end

-- Writes verified files (*.part then rename, libraries first).
local function write_files(root, files)
    local order = {}
    for rel in pairs(files) do order[#order + 1] = rel end
    table.sort(order, function(a, b)
        local la, lb = lib_path(a), lib_path(b)
        if la ~= lb then return la end
        return a < b
    end)
    for _, rel in ipairs(order) do
        local path = root .. "/" .. rel
        mkdirs(path:match("^(.*)/[^/]+$"))
        local f = assert(io.open(path .. ".part", "wb"))
        f:write(files[rel]); f:close()
        assert(os.rename(path .. ".part", path))
    end
    return order
end

function Extensions:installRepoItem(item, cb)
    local root = self:installDir()
    self.app:job(function(http)
        return write_files(root, fetch_item(http, item, root))
    end, function()
        local versions = settings(self):readSetting("repo_installed") or {}
        versions[item.id] = item.version or 1
        settings(self):saveSetting("repo_installed", versions)
        local meta = self:repoMeta()
        if item.path then
            local deps = {}
            for _, d in ipairs(item.deps or {}) do deps[#deps + 1] = d.path end
            meta[item.id] = { path = item.path, deps = deps, repo = item.repo, version = item.version or 1,
                sha256 = item.sha256 }
            -- A layout install replaces an old single-file copy of the same id.
            os.remove(root .. "/" .. safe_name(item.id) .. ".lua")
        else
            meta[item.id] = nil
        end
        settings(self):saveSetting("repo_installed_meta", meta)
        save(self)
        self.app:loadSources()
        self:invalidate()
        if cb then cb() end
    end, function(err) if cb then cb(err) end end)
end

function Extensions:install(row, cb)
    local item = row.repo_item
    local newer = item and (item.version or 1) > math.max(tonumber(row.bundled_version) or 0,
        tonumber(self:installedRepoVersion(row.id)) or 0)
    if row.origin == "suwayomi" then
        return self:suwayomiAction(row, row.installed and (row.has_update and "update" or "uninstall") or "install", cb)
    elseif (row.origin == "catalog" or row.origin == "builtin") and not newer then
        if row.origin == "catalog" then self:setCatalogEnabled(row.id, true) end
        return cb and cb()
    elseif item then
        if row.origin == "catalog" then
            -- Enable the bundled copy too: it is the fallback if the download breaks.
            local enabled = self:enabledCatalog()
            enabled[row.id] = true
            settings(self):saveSetting("enabled_catalog", enabled)
        end
        return self:installRepoItem(item, cb)
    end
    if cb then cb("No download available for " .. tostring(row.name or row.id)) end
end

--- Update every installed extension with a pending update, one after the
-- other. progress(i, n, row) before each; cb(errors) at the end.
function Extensions:updateAll(cb, progress)
    local list = self:updates()
    local errors = {}
    local i = 0
    local function step()
        i = i + 1
        local row = list[i]
        if not row then
            self:invalidate()
            return cb and cb(errors)
        end
        if progress then progress(i, #list, row) end
        self:install(row, function(err)
            if err then errors[#errors + 1] = (row.name or row.id) .. ": " .. tostring(err) end
            step()
        end)
    end
    step()
end

--- Remove a downloaded copy (layout or single file) of `id`.
function Extensions:removeDownload(id)
    local root = self:installDir()
    local meta = self:repoMeta()
    local m = meta[id]
    os.remove(root .. "/" .. safe_name(id) .. ".lua")
    if m and source_path(m.path) then
        os.remove(root .. "/" .. m.path)
        meta[id] = nil
        -- Libraries no other download refers to.
        local used = {}
        for _, other in pairs(meta) do for _, d in ipairs(other.deps or {}) do used[d] = true end end
        for _, d in ipairs(m.deps or {}) do
            if not used[d] and lib_path(d) then os.remove(root .. "/" .. d) end
        end
    end
    settings(self):saveSetting("repo_installed_meta", meta)
    local versions = settings(self):readSetting("repo_installed") or {}
    versions[id] = nil
    settings(self):saveSetting("repo_installed", versions)
    save(self)
end

function Extensions:uninstall(row, cb)
    if row.origin == "suwayomi" then return self:suwayomiAction(row, "uninstall", cb) end
    if row.repo_installed or row.origin == "repo" or row.origin == "extension" then self:removeDownload(row.id) end
    if row.origin == "catalog" then
        self:setCatalogEnabled(row.id, false)
    else
        self.app:loadSources()
    end
    self:invalidate()
    if cb then cb() end
end

function Extensions:suwayomiAction(row, action, cb)
    local cfg = settings(self):readSetting("suwayomi")
    local pkg = row.suwayomi and (row.suwayomi.pkgName or row.suwayomi.pkg_name)
    self.app:job(function(http)
        local Suwayomi = dofile(HERE .. "suwayomi.lua")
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
