-- Settings import ("move my settings to the e-reader"): our JSON format, a
-- synthetic Mihon .tachibk with (private) preferences, link files, junk and
-- oversized input, then the full UI flow (import → confirm → apply) and export.
-- Deterministic and offline: the HTTP client is a mock.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef("int setenv(const char *name, const char *value, int overwrite);")
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1) -- background jobs run inline
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1) -- no Wi-Fi prompt
os.execute("rm -rf /tmp/mangalibrary-configimport-test && mkdir -p /tmp/mangalibrary-configimport-test")
local TMP = "/tmp/mangalibrary-configimport-test"
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local json = require("dkjson")
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local CI = dofile(HERE .. "configimport.lua")
local Backup = dofile(HERE .. "backup.lua")
local PB, Gzip = Backup.PB, Backup.Gzip

local checks = 0
local function check(cond, msg)
    if not cond then error("FAIL: " .. msg, 2) end
    checks = checks + 1
end
local function progress(s) print(s); io.stdout:flush() end
local function fails(fn, pattern, msg)
    local ok, err = pcall(fn)
    check(not ok, msg .. " (should fail)")
    if pattern then check(tostring(err):find(pattern), msg .. ": unexpected error " .. tostring(err)) end
    return err
end
local function contains(list, pattern)
    for _, l in ipairs(list) do if tostring(l):find(pattern) then return true end end
    return false
end

-- Secrets used below: none may appear in any summary, report or error.
local API_KEY = "sk-sync-SECRET-0123456789abcdef"
local AL_TOKEN = "eyJhbGciOiJIUzI1NiJ9.eyJleHAiOjQxMDI0NDQ4MDB9.anilistSECRETsig"
local MAL_TOKEN = "malACCESS-SECRET-abcdefghij"
local MAL_REFRESH = "malREFRESH-SECRET-abcdefghij"
local MU_TOKEN = "muSESSION-SECRET-0123456789"
local KITSU_TOKEN = "kitsuACCESS-SECRET-0123456789"
local SUWA_PASS = "suwa-SECRET-pass"
local SECRETS = { API_KEY, AL_TOKEN, MAL_TOKEN, MAL_REFRESH, MU_TOKEN, KITSU_TOKEN, SUWA_PASS, "SECRET" }
local function no_secrets(text, where)
    for _, s in ipairs(SECRETS) do check(not tostring(text):find(s, 1, true), where .. " leaks a secret") end
end

-- ------------------------------------------------------------ JSON format
local config_doc = {
    mangalibrary_config = 1,
    _comment = "ignored silently",
    syncyomi = { url = "https://sync.example.org/", api_key = API_KEY },
    trackers = {
        anilist = { token = AL_TOKEN, username = "reader" },
        myanimelist = { token = MAL_TOKEN, refresh_token = MAL_REFRESH, expires = 4102444800, client_id = "abc123" },
        mangaupdates = MU_TOKEN,                -- a bare token string is accepted
        kitsu = { token = "short" },             -- too short: rejected
        komga = { token = "x" },                 -- unknown service
    },
    extension_repos = { "https://repo.example.org/manga/index.json", "ftp://bad", "https://repo.example.org/manga/index.json" },
    suwayomi = { url = "http://192.168.1.10:4567/", username = "me", password = SUWA_PASS, auth_mode = "basic" },
    enabled_sources = { "flamecomics", "no-such-source", "Bad Id!" },
    prefs = { reader_mode = "rtl", download_ahead = 3, show_nsfw = "yes", last_library_update = 5, evil = true,
        library_filter = { unread = true } },
    unknown_top = 1,
}
local parsed = CI.parse(json.encode(config_doc))
check(parsed.kind == "config", "JSON detected")
local c = parsed.config
check(c.syncyomi.url == "https://sync.example.org" and c.syncyomi.api_key == API_KEY, "syncyomi kept, trailing slash trimmed")
check(c.trackers.anilist.token == AL_TOKEN and c.trackers.anilist.expires == 4102444800, "AniList token + JWT expiry")
check(c.trackers.mal and c.trackers.mal.client_id == "abc123", "myanimelist alias -> mal")
check(c.trackers.mangaupdates.token == MU_TOKEN, "bare token string")
check(c.trackers.kitsu == nil and c.trackers.komga == nil, "short token and unknown tracker rejected")
check(c.extension_repos == nil and contains(parsed.warnings, "extension_repos: no longer used"),
    "Lua extension servers of older settings files are ignored, with a note")
check(c.suwayomi.url == "http://192.168.1.10:4567" and c.suwayomi.password == SUWA_PASS, "suwayomi")
check(c.enabled_sources == nil and contains(parsed.warnings, "enabled_sources: no longer used"),
    "built-in sources of older settings files are ignored, with a note")
check(c.prefs.reader_mode == "rtl" and c.prefs.download_ahead == 3 and c.prefs.library_filter.unread, "prefs kept")
check(c.prefs.show_nsfw == nil and c.prefs.last_library_update == nil and c.prefs.evil == nil, "bad/unknown prefs dropped")
check(contains(parsed.warnings, "unknown_top") and contains(parsed.warnings, "komga")
    and not contains(parsed.warnings, "_comment"), "warnings for unknown keys")
no_secrets(table.concat(parsed.warnings, "\n"), "warnings")
fails(function() CI.parse('{"mangalibrary_config": 99}') end, "newer", "newer format")
fails(function() CI.parse('{"hello": 1}') end, "Not a KomaHon", "foreign JSON")
fails(function() CI.parse('{"mangalibrary_config": 1, ') end, "JSON", "broken JSON")
fails(function() CI.parse('[1,2,3]') end, nil, "JSON list")
progress("PASS JSON config parsing/validation")

-- ---------------------------------------------------------- junk / limits
fails(function() CI.parse("") end, "empty", "empty input")
fails(function() CI.parse(string.rep("x", CI.MAX_BYTES + 1)) end, "20 MB", "oversized input")
fails(function() CI.parse("<!DOCTYPE html><html><body>login</body></html>") end, "web page", "HTML page")
fails(function() CI.parse("just some words\nand more") end, "Not recognized", "plain text")
local junk = {}
for i = 1, 4096 do junk[i] = string.char((i * 7919 + 13) % 256) end
fails(function() CI.parse(table.concat(junk)) end, "Not recognized", "random bytes")
fails(function() CI.parse("\31\139" .. table.concat(junk)) end, nil, "broken gzip")
-- A gzip bomb is cut at the inflate limit.
local saved_max = CI.MAX_INFLATED
CI.MAX_INFLATED = 64 * 1024
fails(function() CI.parse(Gzip.deflate(string.rep("\0", 1024 * 1024))) end, "limit", "gzip bomb")
CI.MAX_INFLATED = saved_max
fails(function() CI.parse(Gzip.deflate("")) end, "Not", "empty backup")
progress("PASS junk and oversized input rejected")

-- ---------------------------------------------------------- link files
local link = CI.parse("  https://my.site/raw/settings.json \n")
check(link.kind == "link" and link.link == "https://my.site/raw/settings.json", "link file")
check(CI.parse("https://github.com/u/r/blob/main/c.json").link == "https://raw.githubusercontent.com/u/r/main/c.json",
    "GitHub blob -> raw")
check(CI.rawUrl("https://pastebin.com/AbC123") == "https://pastebin.com/raw/AbC123", "pastebin raw")
check(CI.isLocalHost("192.168.18.4") and CI.isLocalHost("nas.local") and not CI.isLocalHost("example.org"), "LAN hosts")
fails(function() CI.parse("https://user:pw@evil.example/x") end, "valid", "credentials in link")

local responses, requests = {}, {}
local mock_http = { request = function(_, opts)
    requests[#requests + 1] = opts
    assert(opts.max_bytes == CI.MAX_BYTES, "size limit passed to http")
    local r = responses[opts.url]
    if not r then error("HTTP 404 from " .. (opts.url:match("^%a+://([^/]+)") or "?"), 0) end
    return r
end }
responses["https://my.site/link.txt"] = "https://my.site/settings.json\n"
responses["https://my.site/settings.json"] = json.encode(config_doc)
responses["https://my.site/loop.txt"] = "https://my.site/link.txt"
local via = CI.load(mock_http, { url = "https://my.site/link.txt" })
check(via.kind == "config" and via.via == "https://my.site/settings.json" and via.config.syncyomi, "link followed once")
fails(function() CI.load(mock_http, { url = "https://my.site/loop.txt" }) end, "another link", "link -> link refused")
fails(function() CI.load(mock_http, { url = "http://my.site/settings.json" }) end, "https", "plain http off-LAN refused")
local n_before = #requests
pcall(CI.load, mock_http, { url = "http://192.168.1.2/settings.json" })
check(#requests == n_before + 1 and requests[#requests].allow_http == true, "plain http allowed on LAN")
local err404 = fails(function() CI.load(mock_http, { url = "https://my.site/missing?key=" .. API_KEY }) end, "404", "HTTP error")
no_secrets(err404, "HTTP error")
progress("PASS link files and downloads")

-- ------------------------------------------------- synthetic Mihon backup
local now = os.time()
local FLAME = "8531542650987673943"
local function mihon_backup(with_private)
    local app_prefs = {
        { key = "sync_client_host", type = "string", value = "https://sync.example.org/" },
        { key = "sync_client_api_key", type = "string", value = API_KEY },
        { key = "sync_service", type = "int", value = 1 },
        { key = "anilist_score_type", type = "string", value = "POINT_100" },
        { key = "pref_library_columns_portrait_key", type = "int", value = -1 },
        { key = "last_version_code", type = "long", value = 4102444800123 },
        { key = "pref_reader_brightness", type = "float", value = 0.5 },
        { key = "pref_reader_fullscreen", type = "bool", value = false },
        { key = "library_update_categories", type = "stringset", value = { "1", "2" } },
    }
    if with_private then
        local private = {
            { key = "__PRIVATE_track_token_2", type = "string",
              value = json.encode({ access_token = AL_TOKEN, expires = 4102444800000 }) },
            { key = "__PRIVATE_pref_mangasync_username_2", type = "string", value = "424242" },
            { key = "__PRIVATE_pref_mangasync_password_2", type = "string", value = AL_TOKEN },
            { key = "__PRIVATE_pref_mangasync_displayname_2", type = "string", value = "phone-reader" },
            { key = "__PRIVATE_track_token_1", type = "string", value = json.encode({ refresh_token = MAL_REFRESH,
                access_token = MAL_TOKEN, expires_in = 2678400, created_at = now }) },
            { key = "__PRIVATE_pref_mangasync_username_1", type = "string", value = "malname" },
            { key = "__PRIVATE_pref_mangasync_password_1", type = "string", value = MAL_TOKEN },
            { key = "__PRIVATE_pref_mangasync_username_7", type = "string", value = "777" },
            { key = "__PRIVATE_pref_mangasync_password_7", type = "string", value = MU_TOKEN },
            { key = "__PRIVATE_track_token_3", type = "string", value = json.encode({ access_token = KITSU_TOKEN,
                created_at = now, expires_in = 86400, refresh_token = "kitsuREFRESH-SECRET-x" }) },
            { key = "__PRIVATE_pref_mangasync_username_3", type = "string", value = "kitsu@example.org" },
            { key = "__PRIVATE_pref_mangasync_password_3", type = "string", value = "9999" },
            { key = "__PRIVATE_pref_tracker_auth_expired_3", type = "bool", value = true },
        }
        for _, p in ipairs(private) do app_prefs[#app_prefs + 1] = p end
    end
    local backup = {
        backupManga = {
            { source = FLAME, url = "/series/123", title = "Flame Test", favorite = true, dateAdded = now * 1000,
              categories = { 1 },
              chapters = {
                  { url = "/series/123/aaa111", name = "Chapter 1", read = true, chapterNumber = 1, sourceOrder = 1 },
                  { url = "/series/123/bbb222", name = "Chapter 2", chapterNumber = 2, sourceOrder = 0, lastPageRead = 4 },
              } },
            { source = "1234567890123", url = "/unknown/1", title = "Elsewhere", favorite = true },
        },
        backupCategories = { { name = "Reading", order = 1, id = 1 }, { name = "Later", order = 2, id = 2 } },
        backupSources = { { name = "Flame Comics", sourceId = FLAME }, { name = "Mystery", sourceId = "1234567890123" } },
    }
    backup[PB.UNKNOWN] = Backup.preferenceRecords({
        app = app_prefs,
        sources = { { source_key = "source_" .. FLAME, prefs = { { key = "pref_quality", type = "string", value = "hd" } } } },
        extension_stores = { { indexUrl = "https://example.org/index.min.json", name = "Some repo", contactWebsite = "https://example.org", signingKey = "ab" } },
    })
    return backup
end

-- Codec: preferences decode, and stay byte-identical through a round trip.
local plain = Backup.encode(mihon_backup(true))
local decoded = Backup.decode(plain)
check(Backup.encode(decoded) == plain, "preferences round-trip byte for byte")
local prefs = Backup.preferences(decoded)
check(prefs.app.sync_client_api_key == API_KEY and prefs.app.sync_service == 1, "string/int preference")
check(prefs.app.pref_library_columns_portrait_key == -1, "negative int preference")
check(prefs.app.last_version_code == 4102444800123, "long preference")
check(math.abs(prefs.app.pref_reader_brightness - 0.5) < 1e-6, "float preference")
check(prefs.app.pref_reader_fullscreen == false, "bool preference")
check(#prefs.app.library_update_categories == 2, "string set preference")
check(prefs.sources["source_" .. FLAME].pref_quality == "hd", "source preference")
check(prefs.extension_stores[1].indexUrl == "https://example.org/index.min.json", "extension store")
-- Library export after import keeps the raw preference records.
local converted = Backup.toLibrary(decoded)
local again = Backup.fromLibrary({}, {}, { root_unknown_hex = converted.root_unknown_hex })
check(Backup.preferences(again).app.sync_client_api_key == API_KEY, "preferences survive toLibrary/fromLibrary")
progress("PASS Mihon preference codec")

local fixture = TMP .. "/app.mihon_test.tachibk"
Backup.write(fixture, mihon_backup(true))
local fixture_public = TMP .. "/app.mihon_public.tachibk"
Backup.write(fixture_public, mihon_backup(false))
local raw_fixture = TMP .. "/raw.proto"
do local f = io.open(raw_fixture, "wb"); f:write(Backup.encode(mihon_backup(true))); f:close() end

local bp = CI.parse(CI.readFile(fixture))
check(bp.kind == "backup" and bp.info.private, "tachibk detected with private settings")
check(bp.config.syncyomi.url == "https://sync.example.org" and bp.config.syncyomi.api_key == API_KEY, "SyncYomi from SY keys")
local al = bp.config.trackers.anilist
check(al.token == AL_TOKEN and al.expires == 4102444800 and al.user_id == 424242 and al.username == "phone-reader"
    and al.score_format == "POINT_100", "AniList from Mihon (ms expiry, user id, score format)")
local mal = bp.config.trackers.mal
check(mal.token == MAL_TOKEN and mal.refresh_token == MAL_REFRESH and mal.expires == now + 2678400
    and mal.username == "malname", "MAL from Mihon")
check(bp.config.trackers.mangaupdates.token == MU_TOKEN and bp.config.trackers.mangaupdates.user_id == 777,
    "MangaUpdates session token from the password slot")
check(bp.config.trackers.kitsu == nil and contains(bp.warnings, "Kitsu: not imported"), "expired Kitsu skipped")
check(contains(bp.warnings, "extension repositor"), "Mihon extension repos noted")
no_secrets(table.concat(bp.warnings, "\n"), "backup notes")
check(CI.parse(CI.readFile(raw_fixture)).kind == "backup", "uncompressed protobuf backup")
local pub = CI.parse(CI.readFile(fixture_public))
check(pub.config.syncyomi and not pub.config.trackers and contains(pub.warnings, "private settings"),
    "public backup: SyncYomi only, hint about private settings")
-- Komikku key names
local komikku = CI.fromMihonPreferences({ count = 2, app = { connection_sync_client_host = "https://k.example.org",
    connection_sync_client_api_key = API_KEY } })
check(komikku.syncyomi.url == "https://k.example.org" and komikku.syncyomi.api_key == API_KEY, "Komikku keys")
-- Older installs (seen in a real TachiyomiSY upload): the private token is
-- the string "null" and the MyAnimeList login sits under unprefixed keys.
local legacy = CI.fromMihonPreferences({ count = 3, app = {
    __PRIVATE_track_token_1 = "null", __PRIVATE_pref_tracker_auth_expired_1 = false,
    track_token_1 = '{"refresh_token":"refresh-0123456789abcdef","access_token":"access-0123456789abcdef","token_type":"Bearer","created_at":'
        .. os.time() .. ',"expires_in":2678400}',
    pref_mangasync_username_1 = "someone" } })
check(legacy.trackers and legacy.trackers.mal and legacy.trackers.mal.token == "access-0123456789abcdef"
    and legacy.trackers.mal.refresh_token == "refresh-0123456789abcdef", "legacy unprefixed MyAnimeList login")
progress("PASS Mihon backup settings extraction")

-- --------------------------------------------------------- app + UI flow
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(HERE .. "main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.settings:saveSetting("sync_state", { device_id = "dev-1", etag = "old", cursor = 5 })

-- Options page builds with the new rows.
app:open("options", { kind = "data" })
local labels = {}
for _, row in ipairs(app:top().rows or {}) do labels[#labels + 1] = row.title or row.header end
check(contains(labels, "Import settings from a link") and contains(labels, "Import from a file")
    and contains(labels, "Export settings"), "Data and storage rows")
app:pop()

-- File list finds the fixture and the default path.
local files = CI.findFiles({ TMP })
check(#files >= 2 and contains((function() local t = {} for i, f in ipairs(files) do t[i] = f.name end return t end)(),
    "app.mihon_test.tachibk"), "file scan")
app:open("backup", { mode = "import_file" })
local list_screen = app:top()
UIManager:forceRePaint()
app:pop()
check(list_screen.mode == "import_file", "file picker builds")

-- Import the Mihon backup from a file: confirmation first, nothing applied.
local screen = app:open("backup", { mode = "import", path = fixture })
check(screen.pending, "confirmation pending: " .. table.concat(screen.log, " | "))
UIManager:forceRePaint()
local summary = screen.pending.summary
local stext = CI.summaryText(summary)
no_secrets(stext, "summary")
check(contains(summary.lines, "^SyncYomi: https://sync.example.org %(API key ••••%)"), "summary SyncYomi line: " .. stext)
check(contains(summary.lines, "^AniList: logged in as phone%-reader"), "summary AniList")
check(contains(summary.lines, "^MyAnimeList: logged in"), "summary MAL")
check(contains(summary.lines, "Library: 2 manga %(2 new%), 2 categories, 1 chapters read"), "summary library: " .. stext)
-- With a Suwayomi server (here the default one) no source is "unknown":
-- its Mihon extension is installed on the server when the manga is opened.
check(not contains(summary.warnings, "sources not available"), "no source is reported as missing")
local FLAME = "suwayomi:8531542650987673943"
check(app.settings:readSetting("syncyomi") == nil and not app.library[FLAME .. ":/series/123"], "nothing applied before confirm")
local real_sync, synced_after_import = app.syncNow, false
app.syncNow = function(_, cb) synced_after_import = true; if cb then cb(nil, { added = 1 }) end end
screen:applyImport()
app.syncNow = real_sync
UIManager:forceRePaint()
check(synced_after_import, "importing a SyncYomi login syncs right away")
no_secrets(table.concat(screen.log, "\n"), "apply report")
local sy = app.settings:readSetting("syncyomi")
check(sy and sy.url == "https://sync.example.org" and sy.api_key == API_KEY, "SyncYomi applied")
local st = app.settings:readSetting("sync_state")
check(st.device_id == "dev-1" and st.etag == nil and st.cursor == nil, "sync state reset for the new server")
local tr = app.settings:readSetting("trackers")
check(tr.anilist.token == AL_TOKEN and tr.mal.token == MAL_TOKEN and tr.mangaupdates.token == MU_TOKEN, "trackers applied")
local Trackers = dofile(HERE .. "trackers/init.lua")
check(Trackers.get("anilist").isLoggedIn(tr.anilist) and Trackers.get("mal").isLoggedIn(tr.mal), "trackers logged in")
-- Every manga of a Mihon backup becomes a manga of that Mihon extension on
-- the Suwayomi server (here the default one), with Mihon's own urls as ids.
local e = app.library[FLAME .. ":/series/123"]
do
    -- The manga of a Mihon source the server does not run yet is kept as well.
    local kept = app.library["suwayomi:1234567890123:/unknown/1"]
    check(kept and kept.favorite and kept.manga.title == "Elsewhere", "manga of a source the server lacks is kept")
end
check(e and e.favorite and e.read["/series/123/aaa111"] and e.categories and e.categories[1] == "Reading",
    "library restored via merge: " .. (e and json.encode({ read = e.read, categories = e.categories }) or "missing"))
check(contains(app.categories, "Reading") and contains(app.categories, "Later"), "categories restored")
check(screen.done, "done after apply")
app:pop()
progress("PASS Mihon backup import (confirm → apply)")

-- Import our JSON through a link file over the (mock) network.
app.http_direct = mock_http
local screen2 = app:open("backup", { mode = "import", url = "https://my.site/link.txt" })
check(screen2.pending, "JSON link import pending: " .. table.concat(screen2.log, " | "))
local s2 = CI.summaryText(screen2.pending.summary)
no_secrets(s2, "JSON summary")
check(s2:find("Suwayomi server: http://192.168.1.10:4567 (login ••••)", 1, true), "summary suwayomi")
check(s2:find("extension_repos: no longer used", 1, true), "old Lua extension servers noted")
check(s2:find("Settings: 3", 1, true), "summary prefs: " .. s2)
screen2:applyImport()
no_secrets(table.concat(screen2.log, "\n"), "JSON apply report")
check(app:pref("reader_mode") == "rtl" and app:pref("download_ahead") == 3, "prefs applied")
check(app.settings:readSetting("suwayomi").password == SUWA_PASS, "suwayomi applied")
check(app.settings:readSetting("extension_repos") == nil, "no Lua extension server is stored")
check(app:suwayomiConfig().url == "http://192.168.1.10:4567" and not app:suwayomiShared(), "the imported server is used, not the KomaHon one")
check(app.settings:readSetting("trackers").anilist.username == "reader", "tracker replaced by the newer import")
app:pop()

-- Cancel leaves everything as it was.
responses["https://my.site/other.json"] = json.encode({ mangalibrary_config = 1, prefs = { reader_mode = "webtoon" } })
local screen3 = app:open("backup", { mode = "import", url = "https://my.site/other.json" })
check(screen3.pending, "pending before cancel")
screen3.pending = nil; screen3.done = true
check(app:pref("reader_mode") == "rtl", "cancel changes nothing")
app:pop()
-- Failed download reports without secrets.
local screen4 = app:open("backup", { mode = "import", url = "https://my.site/nothing.json" })
check(screen4.done and not screen4.pending and table.concat(screen4.log):find("404"), "download failure shown")
app:pop()
progress("PASS JSON import from a link")

-- Export → import round trip.
local exported = CI.export(app)
check(exported:find(API_KEY, 1, true), "export contains the API key (by design)")
local back = CI.parse(exported)
check(back.kind == "config" and #back.warnings == 0, "export re-imports cleanly: " .. table.concat(back.warnings, "; "))
check(back.config.syncyomi.api_key == API_KEY and back.config.trackers.mal.refresh_token == MAL_REFRESH
    and back.config.suwayomi.password == SUWA_PASS and back.config.prefs.reader_mode == "rtl",
    "export content")
local ex = app:open("backup", { mode = "export_config" })
check(ex.done and ex.path and io.open(ex.path, "rb"), "export file written")
no_secrets(table.concat(ex.log, "\n"), "export message")
check(CI.parse(CI.readFile(ex.path)).config.syncyomi.api_key == API_KEY, "exported file parses")
os.remove(ex.path)
app:pop()
progress("PASS export")

-- Template in tools/ is valid input (placeholders, so values may be rejected but the format is ours).
local template = CI.readFile(root .. "/tools/config-template.json")
local tp = CI.parse(template)
check(tp.kind == "config" and not contains(tp.warnings, "no longer used"), "config-template.json parses, without settings of older versions")
progress("PASS config-template.json")


os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
print(("configimport: %d checks passed"):format(checks))
os.exit(0)
