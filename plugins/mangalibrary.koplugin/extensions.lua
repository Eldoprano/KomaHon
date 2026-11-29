-- Extension manager (Mihon's Browse → Extensions).
--
-- Three kinds of extensions:
--   * bundled catalog sources (catalog/*.lua, shipped with the plugin and
--     reviewed): "installing" one enables it; nothing is downloaded.
--   * repository sources: a user-added repo URL serving an index.json of Lua
--     adapters with SHA-256 digests; installing downloads into the data dir.
--   * Suwayomi: when a Suwayomi server is configured, genuine Mihon APK
--     extensions are installed on the server and its sources appear here.
local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")

local Extensions = {}
Extensions.__index = Extensions

function Extensions.new(app)
    return setmetatable({ app = app }, Extensions)
end

function Extensions:installDir()
    local dir = DataStorage:getSettingsDir() .. "/mangalibrary-extensions"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end

local function settings(self) return self.app.settings end

function Extensions:enabledCatalog()
    return settings(self):readSetting("enabled_catalog") or {}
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

-- Load enabled catalog adapters into the app (called from App:loadSources).
function Extensions:registerRemoteSources()
    local enabled = self:enabledCatalog()
    for _, item in ipairs(self:catalog()) do
        if enabled[item.id] and item.file then
            local ok, source = pcall(dofile, HERE .. "catalog/" .. item.file)
            if not (ok and self.app:registerSource(source, "catalog")) then
                self.app.source_errors[#self.app.source_errors + 1] = item.file .. ": " .. tostring(source)
            end
        end
    end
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

-- Unified listing for the Extensions tab.
function Extensions:list()
    local rows = {}
    local enabled = self:enabledCatalog()
    for _, source in pairs(self.app.sources) do
        if source.origin == "builtin" or source.origin == "extension" then
            rows[#rows + 1] = { id = source.id, name = source.name, lang = source.lang,
                version = source.version or 1, nsfw = source.nsfw, installed = true,
                origin = source.origin, builtin = source.origin == "builtin",
                description = source.description }
        end
    end
    for _, item in ipairs(self:catalog()) do
        if not (self.app.sources[item.id] and self.app.sources[item.id].origin == "builtin") then
            local loaded = self.app.sources[item.id]
            rows[#rows + 1] = { id = item.id, name = item.name, lang = item.lang,
                version = item.version or 1, nsfw = item.nsfw, description = item.description,
                installed = enabled[item.id] and true or false, origin = "catalog",
                broken_reason = item.broken_reason,
                has_update = loaded and (loaded.version or 1) < (item.version or 1) or false }
        end
    end
    for _, item in ipairs(settings(self):readSetting("repo_index_cache") or {}) do
        local installed = self:installedRepoVersion(item.id)
        rows[#rows + 1] = { id = item.id, name = item.name, lang = item.lang, version = item.version,
            nsfw = item.nsfw, description = item.description, origin = "repo", repo_item = item,
            installed = installed ~= nil, has_update = installed and installed < (item.version or 1) or false }
    end
    for _, item in ipairs(settings(self):readSetting("suwayomi_extensions") or {}) do
        rows[#rows + 1] = { id = "suwayomi-ext:" .. tostring(item.pkgName or item.name), name = item.name,
            lang = item.lang, version = item.versionName or item.version, nsfw = item.nsfw or item.isNsfw,
            installed = item.installed or item.isInstalled, has_update = item.has_update or item.hasUpdate,
            origin = "suwayomi", suwayomi = item }
    end
    table.sort(rows, function(a, b)
        if a.installed ~= b.installed then return a.installed end
        if (a.lang or "") ~= (b.lang or "") then return (a.lang or "") < (b.lang or "") end
        return (a.name or ""):lower() < (b.name or ""):lower()
    end)
    return rows
end

function Extensions:installedRepoVersion(id)
    local versions = settings(self):readSetting("repo_installed") or {}
    return versions[id]
end

function Extensions:setCatalogEnabled(id, value)
    local enabled = self:enabledCatalog()
    enabled[id] = value or nil
    settings(self):saveSetting("enabled_catalog", enabled)
    settings(self):flush()
    self.app:loadSources()
end

-- Repo index format (JSON):
-- [{ "id": "...", "name": "...", "lang": "en", "version": 3, "nsfw": false,
--    "file": "https://.../source.lua", "sha256": "<hex>", "description": "..." }]
function Extensions:refreshRepos(cb)
    local repos = settings(self):readSetting("extension_repos") or {}
    local cfg = settings(self):readSetting("suwayomi")
    self.app:job(function(http)
        local HTTP = dofile(HERE .. "http.lua")
        local items, errors = {}, {}
        for _, url in ipairs(repos) do
            local ok, data = pcall(function()
                return HTTP.decode_json(http:request{ url = url, allow_http = url:match("^http://") ~= nil })
            end)
            if ok and type(data) == "table" then
                for _, item in ipairs(data) do
                    if type(item) == "table" and type(item.id) == "string" and type(item.file) == "string"
                        and type(item.sha256) == "string" then
                        item.repo = url
                        items[#items + 1] = item
                    end
                end
            else errors[#errors + 1] = url .. ": " .. tostring(data) end
        end
        local suwa_ext, suwa_src
        if cfg and cfg.url then
            local ok, result = pcall(function()
                local Suwayomi = dofile(HERE .. "suwayomi.lua")
                local client = Suwayomi.new(http, cfg)
                return { ext = client:extensions(), src = client:sources() }
            end)
            if ok then suwa_ext, suwa_src = result.ext, result.src
            else errors[#errors + 1] = "Suwayomi: " .. tostring(result) end
        end
        return { items = items, errors = errors, suwa_ext = suwa_ext, suwa_src = suwa_src }
    end, function(result)
        settings(self):saveSetting("repo_index_cache", result.items)
        if result.suwa_ext then settings(self):saveSetting("suwayomi_extensions", result.suwa_ext) end
        if result.suwa_src then settings(self):saveSetting("suwayomi_sources", result.suwa_src) end
        settings(self):flush()
        self.app:loadSources()
        if cb then cb(nil, result.errors) end
    end, function(err) if cb then cb(err) end end, { timeout = 90 })
end

local function sha256_hex(data)
    local sha2 = require("ffi/sha2")
    -- ffi/sha2's sha256 already returns lowercase hex.
    return sha2.sha256(data)
end

function Extensions:install(row, cb)
    if row.origin == "catalog" then
        self:setCatalogEnabled(row.id, true)
        return cb and cb()
    elseif row.origin == "repo" then
        local item = row.repo_item
        local dir = self:installDir()
        self.app:job(function(http)
            local code = http:request{ url = item.file, allow_http = item.file:match("^http://") ~= nil,
                max_bytes = 2 * 1024 * 1024 }
            local digest = sha256_hex(code):lower()
            assert(digest == item.sha256:lower(), "Checksum mismatch; extension not installed")
            assert(loadstring(code), "Extension is not valid Lua")
            local path = dir .. "/" .. item.id:gsub("[^%w%._-]", "_") .. ".lua"
            local f = assert(io.open(path .. ".part", "wb"))
            f:write(code); f:close()
            assert(os.rename(path .. ".part", path))
            return path
        end, function()
            local versions = settings(self):readSetting("repo_installed") or {}
            versions[item.id] = item.version or 1
            settings(self):saveSetting("repo_installed", versions)
            settings(self):flush()
            self.app:loadSources()
            if cb then cb() end
        end, function(err) if cb then cb(err) end end)
    elseif row.origin == "suwayomi" then
        self:suwayomiAction(row, row.installed and (row.has_update and "update" or "uninstall") or "install", cb)
    end
end

function Extensions:uninstall(row, cb)
    if row.origin == "catalog" then
        self:setCatalogEnabled(row.id, false)
    elseif row.origin == "repo" or row.origin == "extension" then
        local path = self:installDir() .. "/" .. row.id:gsub("[^%w%._-]", "_") .. ".lua"
        os.remove(path)
        local versions = settings(self):readSetting("repo_installed") or {}
        versions[row.id] = nil
        settings(self):saveSetting("repo_installed", versions)
        settings(self):flush()
        self.app:loadSources()
    elseif row.origin == "suwayomi" then
        return self:suwayomiAction(row, "uninstall", cb)
    end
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
        settings(self):saveSetting("suwayomi_extensions", result.ext)
        settings(self):saveSetting("suwayomi_sources", result.src)
        settings(self):flush()
        self.app:loadSources()
        if cb then cb() end
    end, function(err)
        logger.warn("mangalibrary suwayomi", action, err)
        if cb then cb(err) end
    end, { timeout = 180 })
end

return Extensions
