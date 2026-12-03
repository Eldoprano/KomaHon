-- After a Mihon backup is restored (from a file, from the phone upload, or
-- through "Import settings"), the Mihon extensions its manga need and the
-- Suwayomi server does not run yet are offered once, by name (ui/backup.lua
-- offerExtensions, suwayomi.lua missingExtensions). Install puts them on the
-- server one after another with updateExtension(install: true), which the
-- KomaHon server allows; "Not now" leaves the install on demand. GraphQL is
-- mocked: never a real server. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)

local TMP = "/tmp/mangalibrary-backup-extensions-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local json = require("dkjson")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.downloadDir = function() return TMP .. "/downloads" end
app.message = function() end
local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
local Backup = dofile(app.HERE .. "backup.lua")
local PB = Backup.PB

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end
local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end

local function same(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end
local messages = {}
app.message = function(_, t) messages[#messages + 1] = tostring(t) end

-- ----------------------------------------------------- GraphQL mock server
-- Mihon's source id: a hash of name, language and version.
local ALPHA_EN, ALPHA_FR = Backup.sourceId("Alpha", "en", 1), Backup.sourceId("Alpha", "fr", 1)
local BETA, GAMMA, HAVE, NOWHERE = "7000000000000000001", "7000000000000000002", "7000000000000000003", "7000000000000000004"
local server
local function new_server(base)
    local function ext(pkg, name, lang, installed)
        return { pkgName = pkg, name = name, lang = lang, versionName = "1.4.1", versionCodeLong = 1, isInstalled = installed,
            hasUpdate = false, isObsolete = false, contentWarning = "SAFE", iconUrl = "/i", storeIndexUrl = "https://example.org/k/index.pb" }
    end
    server = { base = base, calls = {}, patches = {}, running = 0, max_running = 0, auth = {},
        -- Which source ids an installed extension provides.
        provides = { ["ext.de.alpha"] = { "1" }, ["ext.en.alpha"] = { ALPHA_EN }, ["ext.fr.alpha"] = { ALPHA_FR },
            ["ext.all.beta"] = { BETA }, ["ext.en.gamma"] = { GAMMA }, ["ext.en.have"] = { HAVE } },
        exts = { ext("ext.de.alpha", "Alpha", "de", false), ext("ext.en.alpha", "Alpha", "en", false),
            ext("ext.fr.alpha", "Alpha", "fr", false), ext("ext.all.beta", "Beta", "all", false),
            ext("ext.en.gamma", "Gamma", "en", false), ext("ext.en.have", "Have", "en", true),
            ext("ext.en.other", "Unrelated", "en", false) } }
    local http = {}
    function http.request(_, req)
        local body = json.decode(req.body or "{}") or {}
        local q, v = body.query or "", body.variables or {}
        server.calls[#server.calls + 1] = q
        check(req.url:sub(1, #base + 1) == base .. "/", "only the server in use: " .. tostring(req.url))
        server.auth[#server.auth + 1] = req.headers and req.headers.Authorization or false
        if server.down then return { code = 503, headers = {}, body = "down" } end
        local function ok(data) return { code = 200, headers = {}, body = json.encode({ data = data }) } end
        if q:find('__type(name:"Mutation")', 1, true) then
            return ok({ __type = { fields = { { name = "addExtensionStore" }, { name = "fetchMangaAndChapters" } } } })
        elseif q:find("fetchExtensions", 1, true) then
            return ok({ fetchExtensions = { extensions = server.exts } })
        elseif q:find("{extensions{", 1, true) then
            return ok({ extensions = { nodes = server.exts } })
        elseif q:find("updateExtension", 1, true) then
            server.patches[#server.patches + 1] = { id = v.id, patch = v.p, at = #server.calls }
            if v.id == server.refuse then
                return { code = 403, headers = {}, body = json.encode({ errors = { { message = "Too many requests, slow down" } } }) }
            end
            for _, e in ipairs(server.exts) do
                if e.pkgName == v.id then
                    if v.p.install then e.isInstalled = true end
                    return ok({ updateExtension = { extension = e } })
                end
            end
            error("unknown extension " .. tostring(v.id))
        elseif q:find("sources{", 1, true) then
            local nodes = {}
            for _, e in ipairs(server.exts) do
                for _, sid in ipairs(e.isInstalled and server.provides[e.pkgName] or {}) do
                    nodes[#nodes + 1] = { id = sid, name = e.name, lang = e.lang, displayName = e.name .. " (" .. e.lang:upper() .. ")",
                        iconUrl = "/icon", supportsLatest = true, isConfigurable = false, contentWarning = "SAFE",
                        extension = { pkgName = e.pkgName, name = e.name, versionName = e.versionName } }
                end
            end
            return ok({ sources = { nodes = nodes } })
        end
        error("Unexpected GraphQL request: " .. q)
    end
    app.http_direct = http
    return server
end
local function asked(text)
    local n = 0
    for _, q in ipairs(server.calls) do if q:find(text, 1, true) then n = n + 1 end end
    return n
end

-- A Mihon backup: manga of five Mihon sources, one of them twice.
local backup_n = 0
local function write_backup(sources)
    backup_n = backup_n + 1
    local spec = { backupManga = {}, backupSources = {} }
    for i, src in ipairs(sources) do
        spec.backupManga[i] = { source = src[1], url = "/title/" .. backup_n .. "-" .. i, title = "Restored " .. i, favorite = true }
        spec.backupSources[#spec.backupSources + 1] = { sourceId = src[1], name = src[2] }
    end
    local path = TMP .. "/b" .. backup_n .. ".tachibk"
    Backup.write(path, spec)
    return path
end
local ALL = { { ALPHA_FR, "Alpha" }, { BETA, "Beta" }, { GAMMA, "Gamma" }, { GAMMA, "Gamma" }, { HAVE, "Have" }, { NOWHERE, "Nowhere Scans" } }
local function restore(path)
    local bs = app:open("backup", { mode = "restore" })
    bs:restore(path)
    return bs
end
local function log_of(bs) return table.concat(bs.log, "\n") end
local function forget()
    for key in pairs(app.library) do app.library[key] = nil end
    app.settings:delSetting("suwayomi_sources"); app.settings:delSetting("suwayomi_extensions")
    app:loadSources()
end

-- ------------------------------------- the KomaHon server: asked once, by name
check(app:suwayomiShared(), "no server set: the KomaHon server")
new_server("https://komahon.example.org")
-- The server already runs "Have": its source is known here.
app.settings:saveSetting("suwayomi_sources", { { id = HAVE, name = "Have", display_name = "Have (EN)", lang = "en" } })
app:loadSources()
local bs = restore(write_backup(ALL))
local pick = bs.ext_prompt
check(pick and pick.name == "mangalibrary_ext_install" and app:top() == pick and not bs.done, "restore waits for an answer on the picker page")
check(asked("fetchExtensions") == 1 and asked("sources{") == 1 and #server.patches == 0, "one look at the server, nothing installed yet")
local names = {}
for i, e in ipairs(pick.items) do names[i] = e.name .. "/" .. e.pkg end
check(same(names, { "Alpha/ext.fr.alpha", "Beta/ext.all.beta", "Gamma/ext.en.gamma" }),
    "the extensions that are missing, each once, the right language of Alpha: " .. table.concat(names, ", "))
local text = strings(pick)
check(text:find("Alpha", 1, true) and text:find("Beta", 1, true) and text:find("Gamma", 1, true)
    and not text:find("Have", 1, true) and not text:find("Unrelated", 1, true), "the list names them")
check(text:find("Install (3)", 1, true) and text:find("Not now", 1, true), "Install (3) and Not now: " .. text)
check(text:find("Nowhere Scans", 1, true) and text:find("1 manga missing", 1, true), "a source no repo has is listed with its manga: " .. text)
check(pick.checked[1] and pick.checked[2] and pick.checked[3], "all checked by default")
check(pick.items[1].count == 1 and pick.items[3].count == 2, "manga per extension (Gamma twice)")
pick:refresh(); pick:refresh()
check(asked("fetchExtensions") == 1, "redraws do not ask again")

-- Install: one after another, then the sources once.
local statuses = {}
local real_refresh = pick.refresh
pick.refresh = function(self, ...) statuses[#statuses + 1] = tostring(self.status) .. "|" .. strings(self); return real_refresh(self, ...) end
local before = #server.calls
pick:run()
check(#server.patches == 3 and server.patches[1].id == "ext.fr.alpha" and server.patches[2].id == "ext.all.beta"
    and server.patches[3].id == "ext.en.gamma", "three installs, in order")
for _, p in ipairs(server.patches) do
    check(p.patch.install == true and next(p.patch, "install") == nil, "patch is exactly { install: true } (what the gate allows)")
end
check(server.patches[2].at == server.patches[1].at + 1 and server.patches[3].at == server.patches[2].at + 1,
    "one request per extension, one after the other")
check(#server.calls - before == 5 and server.calls[#server.calls]:find("sources{", 1, true), "then the lists are read once")
local seen = table.concat(statuses, "|")
check(seen:find("Installing 1/3: Alpha", 1, true) and seen:find("Installing 2/3: Beta", 1, true)
    and seen:find("Installing 3/3: Gamma", 1, true), "progress shown: " .. seen)
check(pick.phase == "done" and not bs.done and pick.installed == 3, "all three installed, the page waits for Done")
check(seen:find("Installing…", 1, true) and seen:find("Installed", 1, true), "progress per extension in the body")
pick:leave()
check(bs.done and not bs.ext_prompt and log_of(bs):find("Installed 3 extensions.", 1, true), "done, with the count")
check(app.sources["suwayomi:" .. ALPHA_FR] and app.sources["suwayomi:" .. BETA] and app.sources["suwayomi:" .. GAMMA],
    "sources reloaded: the restored manga can be opened")
for _, a in ipairs(server.auth) do check(a == false, "no login sent to the KomaHon server") end
for _, q in ipairs(server.calls) do
    check(not q:find("uninstall", 1, true) and not q:find("ExtensionStore(", 1, true), "nothing the gate refuses")
end
app:pop()
-- Restoring the same backup again: nothing left to ask.
bs = restore(write_backup(ALL))
check(bs.done and not bs.ext_prompt and #server.patches == 3, "everything installed: no question")
app:pop()

-- ------------------------------------------------------------- Not now
forget()
new_server("https://komahon.example.org")
bs = restore(write_backup({ { BETA, "Beta" } }))
check(bs.ext_prompt and #bs.ext_prompt.items == 1, "one extension")
before = #server.calls
bs.ext_prompt:leave()
check(bs.done and #server.calls == before and #server.patches == 0, "Not now: nothing installed")
check(log_of(bs):find("installed when you open a manga that needs it", 1, true), "says what happens instead")
local kept
for key in pairs(app.library) do if key:find("suwayomi:" .. BETA, 1, true) then kept = app.library[key] end end
check(kept and kept.favorite and kept.mihon.source_name == "Beta", "the manga is in the library all the same")
app:pop()
-- Opening it later installs the extension on demand, as before.
local install_err = "pending"
app:installSuwayomiSource(kept, function(err) install_err = err end)
check(install_err == nil and #server.patches == 1 and server.patches[1].id == "ext.all.beta" and app.sources["suwayomi:" .. BETA],
    "on-demand install still works: " .. tostring(install_err))

-- ------------------------------------------- a refusal does not stop the rest
forget()
new_server("https://komahon.example.org")
server.refuse = "ext.all.beta"
bs = restore(write_backup({ { ALPHA_EN, "Alpha" }, { BETA, "Beta" }, { GAMMA, "Gamma" } }))
check(bs.ext_prompt.items[1].pkg == "ext.en.alpha", "the English Alpha for the English source id")
-- Only the checked ones are installed.
local pk = bs.ext_prompt
pk.checked[3] = false
pk:run()
check(#server.patches == 2 and pk.phase == "done", "unchecked Gamma is not installed")
pk:leave()
check(bs.done, "done")
bs.done = false
pk = nil
bs:showExtensionPicker({ { name = "Alpha", count = 1, pkg = "ext.en.alpha" }, { name = "Beta", count = 1, pkg = "ext.all.beta" },
    { name = "Gamma", count = 1, pkg = "ext.en.gamma" } }, {}, app:suwayomiConfig(), function() bs.done = true end)
server.patches = {}
bs.ext_prompt:run()
bs.ext_prompt:leave()
check(#server.patches == 3 and bs.done, "all three tried")
check(log_of(bs):find("Installed 2 extensions.", 1, true) and log_of(bs):find("Could not install:\n• Beta: ", 1, true)
    and log_of(bs):find("Too many requests, slow down", 1, true), "the failure is reported with the server's reason: " .. log_of(bs))
app:pop()

-- ------------------------------------------------------ offline, server down
forget()
new_server("https://komahon.example.org")
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "0", 1)
local real_online = app.isOnline
app.isOnline = function() return false end
bs = restore(write_backup({ { BETA, "Beta" } }))
check(bs.done and not bs.ext_prompt and #server.calls == 0, "offline: no question, no request, Wi-Fi is not asked for")
check(log_of(bs):find("installed when you open a manga that needs one", 1, true), "offline: a line says so")
app:pop()
app.isOnline = real_online
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
forget()
server.down = true
bs = restore(write_backup({ { BETA, "Beta" } }))
check(bs.done and not bs.ext_prompt and log_of(bs):find("Could not check the extensions", 1, true), "server down: reported, restore finished")
check(log_of(bs):find("Added 1 manga", 1, true), "the library was restored all the same")
app:pop()

-- ------------------------------------- "Import settings" with a .tachibk file
forget()
new_server("https://komahon.example.org")
local screen = app:open("backup", { mode = "import", path = write_backup({ { GAMMA, "Gamma" } }) })
check(screen.pending, "import asks before applying")
check(#server.calls == 0, "nothing asked before the confirmation")
screen:applyImport()
check(screen.ext_prompt and not screen.done and screen.ext_prompt.items[1].name == "Gamma", "settings import asks as well")
screen.ext_prompt:run()
screen.ext_prompt:leave()
check(screen.done and #server.patches == 1 and app.sources["suwayomi:" .. GAMMA], "installed from the settings import")
app:pop()

-- ------------------------------------------------------------ an own server
forget()
app:setSuwayomiServer({ url = "http://suwayomi.test:4567", username = "me", password = "pw" })
new_server("http://suwayomi.test:4567")
bs = restore(write_backup({ { GAMMA, "Gamma" } }))
check(bs.ext_prompt and #bs.ext_prompt.items == 1, "own server: asked the same way")
bs.ext_prompt:run()
bs.ext_prompt:leave()
check(bs.done and #server.patches == 1 and tostring(server.auth[#server.auth]):find("^Basic "), "installed there, with its login")
app:pop()

print("backup extension checks passed: " .. count)
os.exit(0)
