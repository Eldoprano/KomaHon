-- "Send logs": crash.log tail, secret redaction, device facts, the upload
-- request and the Settings flow. Offline: the HTTP client is a mock.
-- A live upload is tools/manga-tests/logreport_live.lua (not part of run.py).
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef("int setenv(const char *name, const char *value, int overwrite);")
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1) -- background jobs run inline
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1) -- no Wi-Fi prompt
local TMP = "/tmp/mangalibrary-logreport-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local json = require("dkjson")
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local LR = dofile(HERE .. "logreport.lua")

local checks = 0
local function check(cond, msg)
    if not cond then error("FAIL: " .. msg, 2) end
    checks = checks + 1
end
local function progress(s) print(s); io.stdout:flush() end

local API_KEY = "sk-sync-SECRET-0123456789abcdef"
local AL_TOKEN = "alACCESS-SECRET-0123456789"
local MAL_REFRESH = "malREFRESH-SECRET-abcdefghij"
local MAL_CLIENT = "malCLIENTSECRET-abcdefghij"
local SUWA_USER, SUWA_PASS = "kobo-user", "suwa-SECRET@pass/1"
local SECRETS = { API_KEY, AL_TOKEN, MAL_REFRESH, MAL_CLIENT, SUWA_PASS, "SECRET", "suwa-" }
local function no_secrets(text, where)
    for _, s in ipairs(SECRETS) do
        check(not tostring(text):find(s, 1, true), where .. " leaks " .. s .. ":\n" .. tostring(text))
    end
end

-- ----------------------------------------------------------- tail
local big = TMP .. "/big.log"
local f = assert(io.open(big, "wb"))
for i = 1, 20000 do f:write(string.format("line %05d some text here\n", i)) end
f:close()
local tail, size = LR.tail(big, 4096)
check(size == 20000 * 26, "tail reports the file size")
check(#tail <= 4096 + 64 and tail:find("line 20000 some text here\n$"), "tail keeps the end")
check(tail:match("^%[… %d+ earlier bytes not sent …%]\nline %d+ "), "tail starts at a line boundary with a note")
local small = TMP .. "/small.log"
f = assert(io.open(small, "wb")); f:write("only\n"); f:close()
check(LR.tail(small, 4096) == "only\n", "small file sent whole")
check(LR.tail(TMP .. "/missing.log", 10) == nil, "missing file -> nil")
progress("PASS crash.log tail")

-- ----------------------------------------------------------- redaction
local generic = table.concat({
    "Authorization: Bearer abcdefghijklmnop1234",
    "headers = { [\"Authorization\"] = \"Basic dXNlcjpwYXNz\", [\"Cookie\"] = \"session=s3cr3tcookie\" }",
    "Set-Cookie: cf_clearance=clearSECRETvalue; path=/",
    "GET https://api.example.org/v1?page=2&token=SECRETquery&lang=en",
    "GET https://x.example.org/a?api_key=SECRETkey2",
    "url https://user:SECRETpw@host.example.org/path",
    "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJlU0VDUkVU",
    "{\"refresh_token\": \"SECRETrefresh\", \"page\": 3}",
    "password = \"SECRETpass\"",
    "ReaderUI: opened chapter 12, reader mode rtl, basic layout",
}, "\n")
local red = LR.redact(generic, {})
no_secrets(red, "generic patterns")
check(not red:find("abcdefghijklmnop1234", 1, true) and not red:find("dXNlcjpwYXNz", 1, true)
    and not red:find("s3cr3tcookie", 1, true), "header values masked")
check(red:find("page=2&token=••••&lang=en", 1, true), "query token masked, other params kept")
check(red:find("https://user:••••@host.example.org/path", 1, true), "URL password masked, user kept")
check(red:find("\"page\": 3", 1, true), "JSON keeps other fields")
check(red:find("ReaderUI: opened chapter 12, reader mode rtl, basic layout", 1, true), "ordinary lines untouched")
progress("PASS generic redaction")

-- ----------------------------------------------------------- app
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(HERE .. "main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.settings:saveSetting("download_dir", TMP .. "/Manga")
os.execute("mkdir -p " .. TMP .. "/Manga")
app.settings:saveSetting("syncyomi", { url = "https://sync.example.org/", api_key = API_KEY })
app.settings:saveSetting("trackers", {
    anilist = { token = AL_TOKEN, username = "reader" },
    mal = { token = "malACCESS-SECRET-0123456789", refresh_token = MAL_REFRESH, client_id = MAL_CLIENT },
})
app.settings:saveSetting("suwayomi", { url = "https://suwa.example.org", username = SUWA_USER, password = SUWA_PASS,
    auth_mode = "basic" })
app.queue.items[#app.queue.items + 1] = { id = "900", key = "k", source_id = "mangadex", status = "failed",
    manga = { title = "Test Manga" }, chapter = { title = "Ch. 3" },
    error = "HTTP 500 from cdn.example.org?token=" .. API_KEY }
app.queue.items[#app.queue.items + 1] = { id = "901", key = "k2", source_id = "mangadex", status = "done",
    manga = { title = "Test Manga" }, chapter = { title = "Ch. 4" } }

local secrets = LR.secrets(app)
local function has(list, v) for _, x in ipairs(list) do if x == v then return true end end return false end
check(has(secrets, API_KEY) and has(secrets, AL_TOKEN) and has(secrets, MAL_REFRESH) and has(secrets, MAL_CLIENT)
    and has(secrets, SUWA_PASS), "every stored secret found")
check(not has(secrets, "reader") and not has(secrets, SUWA_USER), "usernames are not treated as secrets")
local basic = require("mime").b64(SUWA_USER .. ":" .. SUWA_PASS)
check(has(secrets, basic), "Suwayomi Basic auth value included")
for i = 2, #secrets do check(#secrets[i - 1] >= #secrets[i], "longest secret first") end

-- A crash.log as KOReader would write it, with secrets in odd places.
local log = TMP .. "/crash.log"
f = assert(io.open(log, "wb"))
f:write("11/29/26-10:00:01 INFO  start KOReader\n")
for i = 1, 3000 do f:write("11/29/26-10:00:02 DEBUG filler line ", i, "\n") end
f:write("11/29/26-10:00:03 WARN  sync failed for key ", API_KEY, "\n")
f:write("11/29/26-10:00:03 WARN  GET https://suwa.example.org/api?x=1 Authorization ", basic, "\n")
f:write("11/29/26-10:00:04 ERROR anilist ", AL_TOKEN, " mal ", MAL_REFRESH, " ", MAL_CLIENT, "\n")
f:write("11/29/26-10:00:04 ERROR login ", SUWA_PASS, " encoded ", (SUWA_PASS:gsub("[@/]", { ["@"] = "%40", ["/"] = "%2f" })), "\n")
f:write("11/29/26-10:00:05 INFO  reader user reader opened Test Manga\n")
f:write("THE END\n")
f:close()
local report = LR.collect(app, { paths = { TMP .. "/nope.log", log }, max = 8192 })
no_secrets(report.log, "collected log")
no_secrets(json.encode(report.info), "collected info")
check(report.log:find("THE END\n$") and report.log:find("earlier bytes not sent", 1, true), "log tail capped")
check(report.log:find("sync failed for key ••••", 1, true), "API key masked in the log")
check(report.log:find("INFO  [user] user [user] opened [mangadex manga 1]", 1, true), "username and queue title replaced: "
    .. (report.log:match("[^\n]*opened[^\n]*") or ""))
check(report.app == "komahon" and report.version:find("^" .. app.VERSION:gsub("%.", "%%.") .. " "), "app and version")
local info = report.info
check(type(info.revision) == "string" and info.revision ~= "" and not info.revision:find("$Format", 1, true),
    "revision: " .. tostring(info.revision))
check(type(info.koreader) == "string" and info.koreader ~= "", "KOReader version")
check(info.device ~= nil and report.device == tostring(info.device), "device model")
check(type(info.mem_available_kb) == "number" and type(info.mem_total_kb) == "number", "free memory")
check(type(info.storage) == "table" and info.storage.free_mb >= 0, "storage")
check(info.queue.failed == 1 and info.queue.done == 1, "queue counts")
check(#info.queue_errors == 1 and info.queue_errors[1]:find("[mangadex manga 1]", 1, true)
    and not info.queue_errors[1]:find("Test Manga", 1, true)
    and info.queue_errors[1]:find("token=••••", 1, true), "queue error summary, redacted")
check(info.log_file == "crash.log" and info.log_file_bytes > 8192, "log file noted")
local none = LR.collect(app, { paths = { TMP .. "/nope.log" } })
check(none.log:find("no crash.log found", 1, true) and none.info.log_file == "none", "missing crash.log still sends info")
progress("PASS collect + redact")

-- ----------------------------------------------------------- personal data
local ROOT = TMP .. "/Manga"
app.library["mangadex:abc"] = { source = "mangadex", manga = { id = "a1b2c3d4-uuid-one-piece-0000", title = "One Piece" } }
app.library["weebcentral:x"] = { source = "weebcentral", manga = { id = "/series/01J7XYZ/gate", title = "Gate" } }
app.library["madara:y"] = { source = "madara", manga = { id = "12345", title = "Ao" } }
app.settings:saveSetting("extension_repos", { "https://ext.private-host.example.net/index.json",
    "https://someone.github.io/repo/index.json" })
local trk = app.settings:readSetting("trackers")
trk.anilist.username = "kobofan42"
app.settings:saveSetting("trackers", trk)
local ctx = LR.privacy(app)
local sample = table.concat({
    "opened " .. ROOT .. "/One Piece/Chapter 1052 - The New Era.cbz ok",
    "cover " .. ROOT .. "/Gate/cover.jpg",
    "tb /mnt/onboard/.adds/koreader/plugins/mangalibrary.koplugin/app.lua:123: in function 'x'",
    "book /mnt/onboard/Books/My Private Diary.epub closed",
    "GET https://api.mangadex.org/manga/a1b2c3d4-uuid-one-piece-0000/feed?limit=500 -> 200",
    "GET https://weebcentral.com/series/01J7XYZ/gate -> 403",
    "sync https://sync.example.org/api/sync/content failed",
    "suwayomi https://kobo-user:••••@suwa.example.org/api/graphql",
    "repo https://ext.private-host.example.net/index.json and https://someone.github.io/repo/index.json",
    "Gateway timeout while reading One Piece and Ao no Exorcist; Ao done",
    "anilist user kobofan42 synced; mail me@example.com",
    "wifi ip 192.168.1.23 gateway 192.168.1.1 dns 8.8.8.8 local 127.0.0.1",
    "mac aa:bb:cc:dd:ee:ff v6 fe80::1a2b:3c4d:5e6f:7a8b loopback ::1 std::string",
    "11/29/26-10:00:01 INFO  version 2026.07.1 build 12345 took 10:00:01",
}, "\n")
local out = LR.scrub(LR.redact(sample, LR.secrets(app)), ctx)
local function has_line(p) return out:find(p, 1, true) end
check(has_line("opened " .. ROOT .. "/[file].cbz ok"), "manga file path masked, extension kept")
check(has_line("cover " .. ROOT .. "/[file].jpg"), "cover path masked")
check(has_line("/mnt/onboard/.adds/koreader/plugins/mangalibrary.koplugin/app.lua:123: in function 'x'"), "traceback path kept")
check(has_line("book /mnt/onboard/[file].epub closed"), "other books masked")
check(has_line("GET https://api.mangadex.org/… -> 200") and has_line("GET https://weebcentral.com/… -> 403"),
    "URL host kept, path and query dropped")
check(has_line("sync https://[syncyomi-server]/… failed"), "own SyncYomi host replaced")
check(has_line("suwayomi https://[login]@[suwayomi-server]/…"), "Suwayomi login and host replaced")
check(has_line("repo https://[extension-server]/… and https://someone.github.io/…"), "private extension host replaced, GitHub kept")
check(has_line("Gateway timeout while reading [mangadex manga 2] and Ao no Exorcist; Ao done"),
    "titles replaced; short title only as a word; 2-letter title ignored: " .. (out:match("[^\n]*Gateway[^\n]*") or ""))
check(has_line("anilist user [user] synced; mail [email]"), "username and email replaced")
check(has_line("wifi ip [ip] gateway [ip] dns [ip] local 127.0.0.1"), "IPv4 replaced, loopback kept")
check(has_line("mac [address] v6 [address] loopback ::1 std::string"), "MAC and IPv6 replaced: " .. (out:match("[^\n]*mac [^\n]*") or ""))
check(has_line("11/29/26-10:00:01 INFO  version 2026.07.1 build 12345 took 10:00:01"), "times, versions, short numbers kept")
for _, bad in ipairs({ "One Piece", "The New Era", "Private Diary", "a1b2c3d4", "01J7XYZ", "private-host", "kobofan42",
    "kobo-user", "192.168", "aa:bb", "fe80", "suwa.example", "sync.example", "me@" }) do
    check(not out:find(bad, 1, true), "personal data left: " .. bad .. "\n" .. out)
end
progress("PASS personal data")

-- Background job failures and shown messages end up in the report.
local Async = dofile(HERE .. "async.lua")
Async.run(function() error("boom from a job", 0) end, nil, function() end, { sync = true })
app:message("Could not load One Piece: HTTP 500")
local r2 = LR.collect(app, { paths = { log } })
check(r2.info.recent_job_errors and r2.info.recent_job_errors[#r2.info.recent_job_errors]:find("boom from a job", 1, true),
    "job failures reported")
check(r2.info.recent_messages and r2.info.recent_messages[#r2.info.recent_messages]:find("Could not load [mangadex manga 2]: HTTP 500", 1, true),
    "messages reported, titles replaced")
check(r2.info.services and r2.info.services.syncyomi == true and table.concat(r2.info.services.trackers, ",") == "anilist,mal"
    and r2.info.services.suwayomi == "own", "service flags")
check(type(r2.info.prefs) == "table" and type(r2.info.sources) == "table" and type(r2.info.screens) == "table", "state snapshot")
no_secrets(json.encode(r2), "second report")
check(not json.encode(r2):find("One Piece", 1, true), "no titles in the report")
progress("PASS diagnostics")

-- ----------------------------------------------------------- upload
local calls, ok, err = {}, nil, nil
local reply = { code = 200, body = json.encode({ code = "KH-7Q4M", expires = "2026-12-29 10:00:00.000Z" }) }
local mock = { request = function(_, opts) calls[#calls + 1] = opts; return { body = reply.body, code = reply.code, headers = {} } end }
local URL = "https://logs.example.org/api/hub/public/logs"
check(LR.url(app) == nil or LR.buildConfig().log_url ~= nil, "no log server unless configured")
ok, err = pcall(LR.upload, mock, report, nil)
check(not ok and tostring(err):find("No log server", 1, true) and #calls == 0, "upload refuses without a URL")
app.settings:saveSetting("log_url", "http://plain.example.org/x")
check(LR.url(app) == nil or LR.buildConfig().log_url ~= nil, "plain http URL ignored")
app.settings:saveSetting("log_url", URL)
check(LR.url(app) == URL, "log_url setting used")
local res = LR.upload(mock, report, LR.url(app))
check(res.code == "KH-7Q4M", "code returned")
local c = calls[1]
check(c.url == URL and c.method == "POST", "HTTPS POST to the log endpoint")
check(c.headers["Content-Type"] == "application/json" and not c.headers.Authorization, "JSON, no credentials sent")
local sent = json.decode(c.body)
check(sent.log == report.log and sent.info.device == info.device, "body is the redacted report")
check(#c.body < LR.MAX_LOG + 64 * 1024, "body size bounded")
no_secrets(c.body, "request body")
reply = { code = 429, body = json.encode({ status = 429, message = "Too many logs sent from here. Try again later." }) }
ok, err = pcall(LR.upload, mock, report, URL)
check(not ok and tostring(err):find("429", 1, true) and tostring(err):find("Too many logs", 1, true), "server message shown")
reply = { code = 200, body = "<html>nope</html>" }
ok, err = pcall(LR.upload, mock, report, URL)
check(not ok and tostring(err):find("unexpected answer", 1, true), "bad answer rejected")
progress("PASS upload")

-- ----------------------------------------------------------- UI flow
local shown = {}
app.message = function(_, text) shown[#shown + 1] = tostring(text) end
app.toast = function() end
app.confirm = function(_, text, ok_text, cb) shown[#shown + 1] = tostring(text); check(ok_text == "Send", "confirm button"); cb() end
app.http_direct = mock
reply = { code = 200, body = json.encode({ code = "KH-ABCD", expires = "2026-12-29 10:00:00.000Z" }) }
ffi.cdef("int chdir(const char *path);")
local function send_row()
    app:open("options", { kind = "settings" })
    local found
    for _, r in ipairs(app:top().rows or {}) do if r.title == "Send logs" then found = r end end
    UIManager:forceRePaint()
    app:pop()
    return found
end
local saved_url = app.settings:readSetting("log_url")
app.settings:delSetting("log_url")
local row
if not LR.buildConfig().log_url then
    row = send_row()
    check(row and row.subtitle == "No log server in this build", "row says when no server is set")
    row.cb()
    check(shown[1]:find("no log server", 1, true) and #calls == 3, "no upload without a server")
    shown = {}
end
app.settings:saveSetting("log_url", saved_url)
row = send_row()
check(row and row.cb and row.subtitle:find("Crash log", 1, true), "Settings has a Send logs row")
-- "Sending logs…" is on screen while the upload runs, and gone with the answer.
local function sending_shown()
    for _, w in ipairs(UIManager._window_stack) do
        if w.widget.text and tostring(w.widget.text):find("^Sending logs…") then return true end
    end
    return false
end
local job = app.job
local seen_while_sending
app.job = function(a, fn, on_done, on_error, opts)
    seen_while_sending = sending_shown()
    return job(a, fn, on_done, on_error, opts)
end
row.cb()
check(seen_while_sending == true, "Sending logs… shown while the upload runs")
check(not sending_shown(), "and closed when the code came")
check(shown[1]:find("crash.log", 1, true) and shown[1]:find("deleted after 30 days", 1, true), "confirmation explains what is sent")
check(shown[2] and shown[2]:find("Code: KH-ABCD", 1, true), "code shown: " .. tostring(shown[2]))
check(app:lastLogCode():find("^KH%-ABCD"), "last code remembered")
row = send_row()
check(row.subtitle:find("KH-ABCD", 1, true), "row shows the last code")
reply = { code = 507, body = json.encode({ message = "Log storage is full right now. Try again later." }) }
shown = {}
row.cb()
check(shown[2] and shown[2]:find("Could not send the logs", 1, true) and shown[2]:find("storage is full", 1, true),
    "failure message")
check(seen_while_sending == true and not sending_shown(), "Sending logs… closed on a failure too")
app.job = job
progress("PASS settings flow")

os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
print(("logreport: %d checks passed"):format(checks))
os.exit(0)
