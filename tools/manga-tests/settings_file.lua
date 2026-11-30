-- One settings file sets up a new Kobo (configimport.lua, App:offerSettingsFile,
-- ui/backup.lua applyImport): mangalibrary-config.json at the default place
-- is offered when KomaHon opens, once per file, and nothing is applied before
-- the confirmation. It sets the reader's own server and login, loads that
-- server's sources, and restores the Mihon backup it names ("backup") with
-- the questions of a normal restore: the backup's extension repositories and
-- the extensions its manga need. No secret reaches a summary or the log.
-- GraphQL is mocked: never a real server. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)

local TMP = "/tmp/mangalibrary-settings-file-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/kobo/Mihon")
-- The default place of the settings file, for this test.
local FILE = TMP .. "/kobo/mangalibrary-config.json"
ffi.C.setenv("MANGA_LIBRARY_CONFIG_FILE", FILE, 1)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local json = require("dkjson")
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local CI = dofile(HERE .. "configimport.lua")
local Backup = dofile(HERE .. "backup.lua")
local PB = Backup.PB

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end
local function contains(list, pattern)
    for _, l in ipairs(list) do if tostring(l):find(pattern) then return true end end
    return false
end
local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

-- Secrets used below: none may appear in a summary, report or log line.
local PASSWORD = "server-SECRET-pass-0123"
local AL_TOKEN = "eyJhbGciOiJIUzI1NiJ9.eyJleHAiOjQxMDI0NDQ4MDB9.anilistSECRETsig"
local API_KEY = "sk-sync-SECRET-0123456789abcdef"
local BACKUP_KEY = "sk-backup-SECRET-fedcba9876543210"
local MAL_TOKEN = "malACCESS-SECRET-abcdefghij"
local function no_secrets(text, where)
    for _, s in ipairs({ PASSWORD, AL_TOKEN, API_KEY, BACKUP_KEY, MAL_TOKEN, "SECRET" }) do
        check(not tostring(text):find(s, 1, true), where .. " leaks a secret")
    end
end

local SERVER = "http://192.168.1.20:4569"
local GAMMA, HAVE = "7000000000000000002", "7000000000000000003"

-- A Mihon backup: manga of two Mihon sources, optionally with the phone's
-- extension repositories and its SyncYomi and MyAnimeList logins.
local function write_backup(path, opts)
    opts = opts or {}
    local spec = {
        backupManga = {
            { source = GAMMA, url = "/title/g1", title = "Gamma One", favorite = true,
              chapters = { { url = "/title/g1/1", name = "Chapter 1", read = true, chapterNumber = 1 } } },
            { source = HAVE, url = "/title/h1", title = "Have One", favorite = true },
        },
        backupCategories = { { name = "Reading", order = 1, id = 1 } },
        backupSources = { { sourceId = GAMMA, name = "Gamma" }, { sourceId = HAVE, name = "Have" } },
    }
    local prefs = {}
    if opts.stores then
        prefs.extension_stores = {}
        for i, st in ipairs(opts.stores) do
            prefs.extension_stores[i] = { indexUrl = st[1], name = st[2], contactWebsite = "https://example.org", signingKey = "ab" }
        end
    end
    if opts.logins then
        prefs.app = {
            { key = "sync_client_host", type = "string", value = "https://sync-from-backup.example.org" },
            { key = "sync_client_api_key", type = "string", value = BACKUP_KEY },
            { key = "sync_service", type = "int", value = 1 },
            { key = "__PRIVATE_pref_mangasync_username_1", type = "string", value = "phone-reader" },
            { key = "__PRIVATE_pref_mangasync_password_1", type = "string", value = MAL_TOKEN },
        }
    end
    if next(prefs) then spec[PB.UNKNOWN] = Backup.preferenceRecords(prefs) end
    Backup.write(path, spec)
    return path
end

local function settings_doc(extra)
    local doc = { mangalibrary_config = 1, _how = "a note",
        suwayomi = { url = SERVER .. "/", username = "komahon", password = PASSWORD, auth_mode = "basic", avif_proxy = true } }
    for k, v in pairs(extra or {}) do doc[k] = v end
    return doc
end

-- --------------------------------------------------- the "backup" setting
local config, warnings = CI.sanitize(settings_doc({ backup = " Mihon/library.tachibk " }))
check(config.backup == "Mihon/library.tachibk" and #warnings == 0, "backup: a path is kept, without a warning")
config, warnings = CI.sanitize(settings_doc({ backup = "" }))
check(config.backup == nil and #warnings == 0, "backup: empty means none")
config, warnings = CI.sanitize(settings_doc({ backup = { path = "/x" } }))
check(config.backup == nil and contains(warnings, "^backup: expected the path"), "backup: not a path, warned")
config, warnings = CI.sanitize(settings_doc({ backup = "a\nb" }))
check(config.backup == nil and contains(warnings, "^backup:"), "backup: no control characters")

write_backup(TMP .. "/kobo/Mihon/library.tachibk", { stores = { { "https://a.example/ext/repo.json", "Repo A" } }, logins = true })
write(FILE, json.encode(settings_doc({ backup = "Mihon/library.tachibk",
    trackers = { anilist = { token = AL_TOKEN, username = "reader" } } })))
local parsed = CI.prepare(nil, { path = FILE }, {})
check(parsed.kind == "config" and parsed.backup == nil and parsed.config.backup == nil,
    "the result is plain data: no raw backup, no path left in the settings")
check(parsed.backup_path == TMP .. "/kobo/Mihon/library.tachibk", "a name is looked up next to the settings file")
local n = 0
for _ in pairs(parsed.restored.library) do n = n + 1 end
check(n == 2 and #parsed.restored.categories == 1, "the backup's library and categories are converted")
check(parsed.restored.library["suwayomi:" .. GAMMA .. ":/title/g1"],
    "with a server in the file its manga belong to that server's sources, also on a device that had none")
check(#parsed.extension_stores == 1 and parsed.extension_stores[1].url == "https://a.example/ext/repo.json"
    and parsed.extension_stores[1].name == "Repo A", "the backup's extension repositories come along")
check(not contains(parsed.warnings, "not used"), "and are not reported as unused")
check(parsed.config.suwayomi.url == SERVER and parsed.config.suwayomi.password == PASSWORD, "the server and its login")
check(parsed.config.trackers.anilist.token == AL_TOKEN and parsed.config.trackers.mal.token == MAL_TOKEN,
    "tracker logins: the file's, and the backup's where the file has none")
check(parsed.config.syncyomi.api_key == BACKUP_KEY and parsed.config.syncyomi.url == "https://sync-from-backup.example.org",
    "SyncYomi from the backup when the file names none")

write(FILE, json.encode(settings_doc({ backup = TMP .. "/kobo/Mihon/library.tachibk",
    syncyomi = { url = "https://sync.example.org", api_key = API_KEY },
    trackers = { mal = { token = "malFILE-token-0123456789" } } })))
parsed = CI.prepare(nil, { path = FILE }, {})
check(parsed.restored and parsed.backup_path == TMP .. "/kobo/Mihon/library.tachibk", "a full path works too")
check(parsed.config.syncyomi.api_key == API_KEY and parsed.config.trackers.mal.token == "malFILE-token-0123456789",
    "what the settings file sets wins over the backup")

local fake_app = { settings = { readSetting = function() return nil end }, library = {} }
local summary = CI.summary(fake_app, parsed)
local stext = CI.summaryText(summary)
no_secrets(stext, "summary")
check(contains(summary.lines, "^Suwayomi server: http://192%.168%.1%.20:4569 %(login ••••%)"), "summary: server, login masked: " .. stext)
check(contains(summary.lines, "^Library: 2 manga %(2 new%), 1 category, 1 chapters read"), "summary: the library: " .. stext)

-- A backup that cannot be used is a note; the settings still import.
for _, case in ipairs({
    { "missing.tachibk", "Cannot open", "a missing file" },
    { "mangalibrary-config.json", "is not a Mihon backup", "a file that is no backup" },
}) do
    write(FILE, json.encode(settings_doc({ backup = case[1] })))
    parsed = CI.prepare(nil, { path = FILE }, {})
    check(parsed.restored == nil and parsed.extension_stores == nil and parsed.config.suwayomi.url == SERVER
        and contains(parsed.warnings, "^Backup not restored: .*" .. case[2]), case[3] .. ": noted, settings kept")
    no_secrets(table.concat(parsed.warnings, "\n"), "note")
end
parsed = CI.prepare(nil, { bytes = json.encode(settings_doc({ backup = "library.tachibk" })) }, {})
check(parsed.restored == nil and contains(parsed.warnings, "full path"), "a bare name without a settings file's folder: noted")
parsed = CI.prepare(nil, { bytes = json.encode(settings_doc()) }, {})
check(parsed.restored == nil and #parsed.warnings == 0, "no backup named: nothing restored, nothing noted")

-- ------------------------------------------------- offered once per file
local store = {}
local settings = { readSetting = function(_, k) return store[k] end, saveSetting = function(_, k, v) store[k] = v end }
os.remove(FILE)
check(CI.newFile(settings) == nil, "no file: nothing to offer")
write(FILE, json.encode(settings_doc()))
local path, stamp = CI.newFile(settings)
check(path == FILE and type(stamp) == "string", "a file at the default place is found")
check(CI.newFile(settings) == FILE, "and found again until it was offered")
CI.markOffered(settings, stamp)
check(CI.newFile(settings) == nil, "an offered file is not offered again")
write(FILE, json.encode(settings_doc({ prefs = { reader_mode = "rtl" } })))
check(CI.newFile(settings) == FILE, "a changed file is offered again")
local listed = CI.findFiles({})
check(#listed == 1 and listed[1].path == FILE and listed[1].kind == "settings", "Import from a file lists it as well")

-- The example in tools/ is a settings file with the basics.
local template = CI.parse(CI.readFile(root .. "/tools/config-template.json"))
check(template.kind == "config" and template.config.suwayomi and template.config.syncyomi and template.config.trackers
    and template.config.backup == "mihon-backup.tachibk", "config-template.json: server, backup, SyncYomi, trackers")
check(#template.warnings == 0, "config-template.json: nothing in it is unknown or invalid: " .. table.concat(template.warnings, "; "))

-- ------------------------------------------------------ the app and a server
local Manga = dofile(HERE .. "main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.downloadDir = function() return TMP .. "/downloads" end
app.message = function() end
app.autoSync = function() end
local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end
local function log_of(screen) return table.concat(screen.log, "\n") end

local server
local function new_server()
    local function ext(pkg, name, installed)
        return { pkgName = pkg, name = name, lang = "en", versionName = "1.4.1", versionCodeLong = 1, isInstalled = installed,
            hasUpdate = false, isObsolete = false, contentWarning = "SAFE", iconUrl = "/i", storeIndexUrl = "https://example.org/k/index.pb" }
    end
    server = { calls = {}, auth = {}, installs = {}, added = {},
        stores = { "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb" },
        provides = { ["ext.en.gamma"] = GAMMA, ["ext.en.have"] = HAVE },
        exts = { ext("ext.en.gamma", "Gamma", false), ext("ext.en.have", "Have", true), ext("ext.en.other", "Unrelated", false) } }
    local http = {}
    function http.request(_, req)
        local body = json.decode(req.body or "{}") or {}
        local q, v = body.query or "", body.variables or {}
        server.calls[#server.calls + 1] = q
        check(req.url:sub(1, #SERVER + 1) == SERVER .. "/", "only the server of the settings file is asked: " .. tostring(req.url))
        server.auth[#server.auth + 1] = req.headers and req.headers.Authorization or false
        if server.down then return { code = 503, headers = {}, body = "down" } end
        local function ok(data) return { code = 200, headers = {}, body = json.encode({ data = data }) } end
        if q:find('__type(name:"Mutation")', 1, true) then
            return ok({ __type = { fields = { { name = "addExtensionStore" }, { name = "fetchMangaAndChapters" } } } })
        elseif q:find("addExtensionStore", 1, true) then
            server.added[#server.added + 1] = v.u
            server.stores[#server.stores + 1] = v.u
            return ok({ addExtensionStore = { extensionStore = { indexUrl = v.u, name = "S" } } })
        elseif q:find("extensionStores{", 1, true) then
            local nodes = {}
            for _, u in ipairs(server.stores) do nodes[#nodes + 1] = { indexUrl = u, name = "S", isLegacy = false } end
            return ok({ extensionStores = { nodes = nodes } })
        elseif q:find("fetchExtensions", 1, true) then
            return ok({ fetchExtensions = { extensions = server.exts } })
        elseif q:find("{extensions{", 1, true) then
            return ok({ extensions = { nodes = server.exts } })
        elseif q:find("updateExtension", 1, true) then
            server.installs[#server.installs + 1] = v.id
            for _, e in ipairs(server.exts) do
                if e.pkgName == v.id then
                    e.isInstalled = true
                    return ok({ updateExtension = { extension = e } })
                end
            end
            error("unknown extension " .. tostring(v.id))
        elseif q:find("sources{", 1, true) then
            local nodes = {}
            for _, e in ipairs(server.exts) do
                local sid = e.isInstalled and server.provides[e.pkgName]
                if sid then
                    nodes[#nodes + 1] = { id = sid, name = e.name, lang = e.lang, displayName = e.name .. " (EN)",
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
local function all_with_login()
    local login = "Basic " .. require("ffi/sha2").bin_to_base64("komahon:" .. PASSWORD)
    for _, a in ipairs(server.auth) do if a ~= login then return false end end
    return #server.auth > 0
end
-- A new start of KOReader: the file is looked for once per start.
local function restart()
    while app:top() do app:pop() end
    app.settings_file_checked = nil
    app:home()
    return app:top()
end

-- ------------------------------------ a new Kobo: server, login and a backup
os.remove(FILE)
local screen = restart()
check(screen.name ~= "mangalibrary_backup", "no settings file: KomaHon opens on the library")
check(app:suwayomiShared(), "and reads from the KomaHon server")

new_server()
write_backup(TMP .. "/kobo/Mihon/library.tachibk", { stores = {
    { "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json", "Keiyoushi" }, -- the server has it
    { "https://a.example/ext/repo.json", "Repo A" } } })
write(FILE, json.encode(settings_doc({ backup = "Mihon/library.tachibk",
    trackers = { anilist = { token = AL_TOKEN, username = "reader" } } })))
screen = restart()
check(screen.name == "mangalibrary_backup" and screen.mode == "import" and screen.pending,
    "a settings file at the default place: KomaHon opens on what it sets")
UIManager:forceRePaint()
local shown = strings(screen)
no_secrets(shown, "the confirmation")
check(shown:find("Suwayomi server: http://192.168.1.20:4569 (login ••••)", 1, true) and shown:find("Library: 2 manga", 1, true)
    and shown:find("AniList: logged in as reader", 1, true), "the confirmation lists server, library and tracker: " .. shown)
check(#server.calls == 0 and app:suwayomiShared() and next(app.library) == nil and not app.settings:readSetting("trackers"),
    "nothing is applied or asked of the server before the confirmation")

screen:applyImport()
local cfg, shared = app:suwayomiConfig()
check(not shared and cfg.url == SERVER and cfg.username == "komahon" and cfg.password == PASSWORD and cfg.avif_proxy == true,
    "Apply: the reader's own server with its login")
check((app.settings:readSetting("trackers") or {}).anilist.token == AL_TOKEN, "the tracker login")
check(app.library["suwayomi:" .. GAMMA .. ":/title/g1"] and app.library["suwayomi:" .. HAVE .. ":/title/h1"], "the backup's library")
check(app.sources["suwayomi:" .. HAVE] ~= nil, "the server's sources are loaded right away")
check(log_of(screen):find("Connected to the Suwayomi server: 1 sources", 1, true), "and the log says so: " .. log_of(screen))
check(log_of(screen):find(FILE .. " holds your passwords", 1, true), "a line asks to delete the file")
check(screen.repo_prompt and #screen.repo_prompt.missing == 1 and not screen.done,
    "then the question of a restore: the backup's repository the server lacks")
check(strings(screen):find("Add 1 extension repo from the backup to your Suwayomi server?", 1, true)
    and strings(screen):find("Repo A", 1, true), "asked by name")
screen:addRepos()
check(#server.added == 1 and server.added[1] == "https://a.example/ext/repo.json", "Add: that repository goes to the server")
check(screen.ext_prompt and #screen.ext_prompt.install == 1 and screen.ext_prompt.install[1].name == "Gamma" and not screen.done,
    "then the extensions the backup uses that the server does not run")
check(strings(screen):find("Your backup uses 1 extension that isn't installed yet. Install it now?", 1, true), "the same question as after a restore")
screen:installExtensions()
check(screen.done and #server.installs == 1 and server.installs[1] == "ext.en.gamma" and app.sources["suwayomi:" .. GAMMA],
    "Install: on the server, and its source is there")
check(all_with_login(), "every request carried the login of the settings file")
no_secrets(log_of(screen), "the log")
UIManager:forceRePaint()
no_secrets(strings(screen), "the last screen")

local calls = #server.calls
screen = restart()
check(screen.name ~= "mangalibrary_backup" and #server.calls == calls, "the next start: the same file is not offered again")
check(app.library["suwayomi:" .. GAMMA .. ":/title/g1"] ~= nil, "what it brought stays")

-- ------------------------------------------------ a changed file; Cancel
app:setSuwayomiServer(nil)
new_server()
write(FILE, json.encode(settings_doc({ prefs = { reader_mode = "webtoon" } })))
screen = restart()
check(screen.name == "mangalibrary_backup" and screen.pending, "a changed file is offered")
-- The Cancel button of the confirmation.
UIManager:forceRePaint()
local S = dofile(HERE .. "ui/kit.lua").S
local x, y, cancelled = screen.m.edge + S(10), screen.m.h - S(40), false
for i = #screen.hits, 1, -1 do
    local hit = screen.hits[i]
    if x >= hit.x and x < hit.x + hit.w and y >= hit.y and y < hit.y + hit.h then
        hit.tap()
        cancelled = true
        break
    end
end
check(cancelled and not screen.pending and screen.done and log_of(screen):find("Nothing was changed", 1, true), "Cancel is there and ends it")
check(app:suwayomiShared() and app:pref("reader_mode") ~= "webtoon" and #server.calls == 0, "Cancel: nothing changed, nothing asked")
screen = restart()
check(screen.name ~= "mangalibrary_backup", "a file that was declined is not offered again")
local picker = app:open("backup", { mode = "import", path = FILE })
check(picker.pending and not picker.auto, "it can still be imported from Settings → Data and storage")
app:pop()

-- --------------------------------------- the server cannot be reached; offline
new_server()
server.down = true
write(FILE, json.encode(settings_doc({ backup = "Mihon/library.tachibk", prefs = { reader_mode = "rtl" } })))
screen = restart()
check(screen.pending, "offered")
screen:applyImport()
check(screen.done and not screen.repo_prompt and not screen.ext_prompt, "server down: the import still ends")
check(log_of(screen):find("Could not reach the Suwayomi server", 1, true)
    and log_of(screen):find("Settings → Suwayomi server", 1, true), "and says where to check the address and login")
check(select(1, app:suwayomiConfig()).url == SERVER and app:pref("reader_mode") == "rtl", "the settings are applied all the same")
no_secrets(log_of(screen), "the log of a failed connection")

app:setSuwayomiServer(nil)
new_server()
local real_online = app.isOnline
app.isOnline = function() return false end
write(FILE, json.encode(settings_doc({ backup = "Mihon/library.tachibk" })))
screen = restart()
screen:applyImport()
check(screen.done and #server.calls == 0, "without Wi-Fi: applied, no request, Wi-Fi is not asked for")
check(select(1, app:suwayomiConfig()).url == SERVER, "the server is set for when Wi-Fi is back")
app.isOnline = real_online

-- A file that is not ours does not stop KomaHon from opening.
write(FILE, "{ this is not json")
screen = restart()
check(screen.name == "mangalibrary_backup" and screen.done and not screen.pending
    and log_of(screen):find("Import failed", 1, true), "a broken file: said once, nothing applied")
screen = restart()
check(screen.name ~= "mangalibrary_backup", "and not again until it changes")

os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
print("settings file checks passed: " .. count)
os.exit(0)
