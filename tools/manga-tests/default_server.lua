-- The default Suwayomi server (suwayomi.lua Suwayomi.defaultUrl/config):
-- KomaHon works without any setting, on the KomaHon server named in
-- buildconfig.lua. That server is shared by every reader and sits behind a
-- gate, so this checks that no login is sent to it, that nothing which would
-- change it is even asked, that a refusal (HTTP 403 with a reason) is passed
-- on as the server wrote it, and that extension updates are done by the
-- server. An own server keeps working as before. No network: http is a stub.
local repo = assert(os.getenv("MANGA_REPO") or arg[1], "Set MANGA_REPO to the checkout path")
local PLUGIN = repo .. "/plugins/mangalibrary.koplugin/"
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite); int unsetenv(const char *name);]]
local Suwayomi = dofile(PLUGIN .. "suwayomi.lua")
local json = require("dkjson")

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. tostring(message), 2) end
    count = count + 1
end
local function settings(values)
    return { readSetting = function(_, key) return values[key] end }
end
-- Stub http.lua: routes on a substring of the GraphQL document.
local function stub(routes)
    local http = { calls = {} }
    function http:request(opts)
        local multipart = tostring(opts.headers and opts.headers["Content-Type"] or ""):find("multipart", 1, true)
        local req = (not multipart and json.decode(opts.body or "{}")) or {}
        local call = { url = opts.url, headers = opts.headers or {}, query = multipart and "MULTIPART restoreBackup" or (req.query or ""),
            variables = req.variables or {} }
        self.calls[#self.calls + 1] = call
        for _, r in ipairs(routes) do
            if call.query:find(r[1], 1, true) then
                local res = r[2]
                if type(res) == "function" then res = res(call) end
                if res.__http then return res.__http end
                return { code = 200, headers = {}, body = json.encode({ data = res }) }
            end
        end
        error("Unexpected GraphQL request: " .. call.query)
    end
    function http:asked(text)
        local n = 0
        for _, c in ipairs(self.calls) do if c.query:find(text, 1, true) then n = n + 1 end end
        return n
    end
    return http
end
local function refuse(reason)
    return { __http = { code = 403, headers = {}, body = json.encode({ errors = { { message = reason } } }) } }
end

-- ------------------------------------------------------------ build config
local built = dofile(PLUGIN .. "buildconfig.lua")
check(built.suwayomi_url == "https://suwayomi.eldo.makes.moe", "buildconfig.lua names the KomaHon server")
check(built.log_url == "https://koma-hon.makes.moe/api/hub/public/logs"
    and built.login_url == "https://koma-hon.makes.moe/api/komahon/login" and built.backup_url == nil,
    "buildconfig.lua names the log and login servers; the backup drop is derived")
check(built.username == nil and built.password == nil and built.suwayomi_username == nil, "no login in the build config")

local TMP = "/tmp/mangalibrary-default-server-test/"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
local function write(name, text)
    local f = assert(io.open(TMP .. name, "w")); f:write(text); f:close()
end
local saved_env = os.getenv("MANGA_LIBRARY_SUWAYOMI_URL")
ffi.C.unsetenv("MANGA_LIBRARY_SUWAYOMI_URL")
write("buildconfig.lua", 'return { suwayomi_url = "https://shared.example.org/" }')
check(Suwayomi.defaultUrl(TMP) == "https://shared.example.org", "default server from buildconfig.lua")
write("buildconfig.local.lua", 'return { suwayomi_url = "https://mine.example.org" }')
check(Suwayomi.defaultUrl(TMP) == "https://mine.example.org", "buildconfig.local.lua wins")
write("buildconfig.local.lua", 'return { log_url = "https://logs.example.org/x" }')
check(Suwayomi.defaultUrl(TMP) == "https://shared.example.org", "a local file without the key keeps the default")
write("buildconfig.local.lua", "return { suwayomi_url = false }")
check(Suwayomi.defaultUrl(TMP) == nil, "false: a build without a default server")
write("buildconfig.local.lua", 'return { suwayomi_url = "http://plain.example.org" }')
check(Suwayomi.defaultUrl(TMP) == nil, "the default server must be https")
os.remove(TMP .. "buildconfig.local.lua")
ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", "https://env.example.org", 1)
check(Suwayomi.defaultUrl(TMP) == "https://env.example.org", "$MANGA_LIBRARY_SUWAYOMI_URL wins (tests)")
ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", "none", 1)
check(Suwayomi.defaultUrl(TMP) == nil and Suwayomi.config(settings({}), TMP) == nil, "none: no default server")
ffi.C.unsetenv("MANGA_LIBRARY_SUWAYOMI_URL")

-- ------------------------------------------------------ which server
local cfg, shared = Suwayomi.config(settings({}), TMP)
check(shared and cfg.url == "https://shared.example.org" and cfg.shared, "nothing set: the default server, marked shared")
check(cfg.username == nil and cfg.password == nil and cfg.auth_mode == "none", "the default server has no login")
check(cfg.avif_proxy == true, "its AVIF converter is used")

-- The author's own setup: a URL and a password. Used exactly as stored.
local OWN = { url = "https://suwa.example.org", username = "reader", password = "pa:ss", avif_proxy = true }
local own_cfg, own_shared = Suwayomi.config(settings({ suwayomi = OWN }), TMP)
check(own_cfg == OWN and not own_shared and own_cfg.shared == nil, "an own server is used as stored")
-- A leftover login without an address never goes to the default server.
cfg, shared = Suwayomi.config(settings({ suwayomi = { username = "reader", password = "pa:ss" } }), TMP)
check(shared and cfg.url == "https://shared.example.org" and cfg.username == nil and cfg.password == nil,
    "a login without an address is not sent to the default server")
-- Typing the default server's address is still the shared server.
cfg, shared = Suwayomi.config(settings({ suwayomi = { url = "https://Shared.example.org/" } }), TMP)
check(shared and cfg.shared, "the default server's address typed by hand is still the shared server")
cfg, shared = Suwayomi.config(settings({ suwayomi = { url = "https://shared.example.org", username = "admin", password = "x" } }), TMP)
check(shared and cfg.username == nil and cfg.password == nil and cfg.auth_mode == "none",
    "the default server's address with a stored login is still the shared server, and the login is not sent")

-- ------------------------------------------------------ no login, no introspection
local SHARED = { url = "https://shared.example.org", auth_mode = "none", avif_proxy = true, shared = true }
local http = stub({ { "aboutServer", { aboutServer = { name = "Suwayomi", version = "v2.4" } } },
    { "sources{", { sources = { nodes = { { id = "101", name = "Alpha", lang = "en", displayName = "Alpha (EN)",
        iconUrl = "/api/v1/extension/icon/a.apk", supportsLatest = true, isConfigurable = true, contentWarning = "SAFE",
        extension = { pkgName = "ext.en.alpha", name = "Alpha", versionName = "1.4.1" } } } } } } })
local c = Suwayomi.new(http, SHARED)
check(next(c:authHeaders()) == nil, "no auth headers on the default server")
check(c:about().version == "v2.4" and #c:sources() == 1, "reads work")
for _, call in ipairs(http.calls) do
    check(call.headers.Authorization == nil and call.headers.Cookie == nil, "no Authorization header sent")
    check(call.url == "https://shared.example.org/api/graphql", "requests go to the default server")
end
check(http:asked("__type") == 0, "no schema introspection (the gate refuses it); the current schema is assumed")
check(c:imageUrl("/api/v1/manga/7/chapter/1/page/0") == "https://shared.example.org/jpeg/api/v1/manga/7/chapter/1/page/0",
    "page images go through the /jpeg/ converter")
local adapter = c:makeSource(c:sources()[1])
check(adapter.id == "suwayomi:101" and next(adapter.icon_headers or {}) == nil, "source adapter, icon without a login")
-- An own server still sends its login.
local own_http = stub({ { "__type", { __type = { fields = { { name = "addExtensionStore" }, { name = "fetchMangaAndChapters" } } } } },
    { "aboutServer", { aboutServer = { version = "v2.4" } } },
    { "extensionStores{", { extensionStores = { nodes = {} } } } })
local own = Suwayomi.new(own_http, OWN)
own:about(); own:repos()
check(own_http.calls[1].headers.Authorization == "Basic " .. Suwayomi._base64("reader:pa:ss"), "own server: login sent")
check(own_http:asked("__type") == 1, "own server: schema introspection as before")

-- ------------------------------------------------------ nothing that changes the shared server
http = stub({})
c = Suwayomi.new(http, SHARED)
local function refused_here(what, fn, ...)
    local ok, err = pcall(fn, ...)
    check(not ok and #http.calls == 0, what .. ": not sent to the shared server")
    return tostring(err)
end
check(refused_here("add repo", c.addRepo, c, "https://example.org/r/index.min.json"):find("picks its extension repositories", 1, true),
    "add repo: the plain line")
refused_here("remove repo", c.removeRepo, c, "https://example.org/r/index.min.json")
refused_here("set repos", c.setRepos, c, { "https://example.org/r/index.min.json" })
refused_here("add missing repos", c.addMissingRepos, c, { { url = "https://example.org/r/index.min.json" } })
check(refused_here("uninstall", c.uninstallExtension, c, "ext.en.alpha"):find("KomaHon server", 1, true), "uninstall: says why")
refused_here("source preference", c.setPreference, c, "101", { position = 0, type = "switch" }, true)

-- ------------------------------------------------------ a refusal is shown as written
local REASON = "This server does not allow changing its settings"
http = stub({ { "extensionStores{", refuse(REASON) }, { "aboutServer", { __http = { code = 403, headers = {}, body = "Forbidden" } } },
    { "fetchExtensions", refuse("Line one\nat some.stack.Trace(Gate.kt:12)") } })
c = Suwayomi.new(http, SHARED)
local ok, err = pcall(c.repos, c)
check(not ok and err == "Suwayomi: " .. REASON, "403 with a reason: the reason, nothing else: " .. tostring(err))
ok, err = pcall(c.about, c)
check(not ok and err:find("rejected the login (HTTP 403)", 1, true), "403 without a reason is still a login problem")
ok, err = pcall(c.extensions, c)
check(not ok and err == "Suwayomi: Line one", "only the first line of a long reason")
-- Same on an own server behind a similar gate.
own_http = stub({ { "__type", { __type = { fields = { { name = "addExtensionStore" } } } } },
    { "extensionStores{", { extensionStores = { nodes = {} } } }, { "addExtensionStore", refuse(REASON) } })
own = Suwayomi.new(own_http, OWN)
ok, err = pcall(own.addRepo, own, "https://example.org/r/index.min.json")
check(not ok and err == "Suwayomi: " .. REASON, "own server behind a gate: its reason: " .. tostring(err))
local r = own:addMissingRepos({ { url = "https://example.org/r/repo.json", name = "R" } })
check(#r.added == 0 and #r.failed == 1 and r.failed[1].error:find(REASON, 1, true), "restore's repo step reports the reason")

-- ------------------------------------------------------ updates happen on the server
local function ext(pkg, name, installed, has_update)
    return { pkgName = pkg, name = name, lang = "en", versionName = "1.4.1", versionCodeLong = 1, isInstalled = installed,
        hasUpdate = has_update, isObsolete = false, contentWarning = "SAFE", iconUrl = "/i", storeIndexUrl = "https://example.org/k/index.pb" }
end
local exts = { ext("ext.en.alpha", "Alpha", true, true), ext("ext.en.beta", "Beta", true, false),
    ext("ext.en.gamma", "Gamma", false, false), ext("ext.en.delta", "Delta", true, true), ext("ext.en.eps", "Epsilon", false, true) }
local patches = {}
local function update_routes()
    return {
        { "fetchExtensions", { fetchExtensions = { extensions = exts } } },
        { "updateExtension", function(call)
            patches[#patches + 1] = call.variables
            if call.variables.id == "ext.en.delta" then return refuse("Delta cannot be updated right now") end
            local e
            for _, x in ipairs(exts) do if x.pkgName == call.variables.id then e = x end end
            e.hasUpdate, e.versionName = false, "1.4.2"
            return { updateExtension = { extension = e } }
        end },
        { "{extensions{", { extensions = { nodes = exts } } },
        { "sources{", { sources = { nodes = {} } } },
    }
end
http = stub(update_routes())
c = Suwayomi.new(http, SHARED)
r = c:updateExtensions()
check(http.calls[1].query:find("fetchExtensions", 1, true), "the server reloads its repos first (fetchExtensions)")
check(#patches == 2 and patches[1].id == "ext.en.alpha" and patches[2].id == "ext.en.delta",
    "only installed extensions with an update: " .. json.encode(patches))
for _, p in ipairs(patches) do
    check(p.p.update == true and next(p.p, "update") == nil, "patch is exactly { update: true } (what the gate allows)")
end
check(#r.updated == 1 and r.updated[1] == "Alpha", "updated ones named")
check(#r.failed == 1 and r.failed[1]:find("Delta", 1, true) and r.failed[1]:find("cannot be updated right now", 1, true),
    "one failing update does not stop the rest, and says why")
check(http.calls[#http.calls].query:find("sources{", 1, true) and type(r.src) == "table" and #r.ext == #exts,
    "then the sources are reloaded")
patches = {}
exts[4].hasUpdate = false
r = Suwayomi.new(stub(update_routes()), SHARED):updateExtensions()
check(#patches == 0 and #r.updated == 0 and #r.failed == 0, "nothing to update: nothing sent")

-- ------------------------------------------------------ a manga the server has not seen
-- (synced from a phone). An own server gets it as a one-manga backup; the
-- shared server takes no uploads, so the manga is looked up with a search.
local known = {}
local function manga_routes(upload)
    return {
        { "__type", { __type = { fields = { { name = "addExtensionStore" }, { name = "fetchMangaAndChapters" } } } } },
        { "aboutServer", { aboutServer = { version = "v2.4" } } },
        { "mangas(condition:{sourceId", function(call)
            local id = known[call.variables.u]
            return { mangas = { nodes = id and { { id = id } } or {} } }
        end },
        { "fetchSourceManga", function(call)
            if call.variables.q == "Found By Search" then known["/manga/found"] = 77 end
            return { fetchSourceManga = { hasNextPage = false, mangas = {} } }
        end },
        { "MULTIPART", upload or function() error("no upload expected") end },
    }
end
http = stub(manga_routes())
c = Suwayomi.new(http, SHARED)
check(c:resolveManga("101", { id = "/manga/found", title = "Found By Search" }) == 77, "shared server: found through a search")
check(http:asked("MULTIPART") == 0 and http:asked("fetchSourceManga") == 1, "no upload, one search")
ok, err = pcall(c.resolveManga, c, "101", { id = "/manga/absent", title = "Absent" })
check(not ok and err:find("has not seen this manga", 1, true) and http:asked("MULTIPART") == 0, "not found: a plain message, still no upload")
-- An own server behind a gate that refuses uploads: the same way round.
known = {}
http = stub(manga_routes(function() return refuse("Uploads are not allowed") end))
own = Suwayomi.new(http, OWN)
check(own:resolveManga("101", { id = "/manga/found", title = "Found By Search" }) == 77
    and http:asked("MULTIPART") == 1, "own server refusing the upload: search instead")
ok, err = pcall(own.resolveManga, own, "101", { id = "/manga/absent", title = "Absent" })
check(not ok and err == "Suwayomi: Uploads are not allowed", "and its reason when the search does not help: " .. tostring(err))

if saved_env then ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", saved_env, 1) end
print(string.format("PASS default server: %d checks", count))
