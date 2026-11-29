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
check(report.log:find("reader user reader opened Test Manga", 1, true), "username lines kept")
check(report.app == "komahon" and report.version:find("^" .. app.VERSION:gsub("%.", "%%.") .. " "), "app and version")
local info = report.info
check(type(info.revision) == "string" and info.revision ~= "" and not info.revision:find("$Format", 1, true),
    "revision: " .. tostring(info.revision))
check(type(info.koreader) == "string" and info.koreader ~= "", "KOReader version")
check(info.device ~= nil and report.device == tostring(info.device), "device model")
check(type(info.mem_available_kb) == "number" and type(info.mem_total_kb) == "number", "free memory")
check(type(info.storage) == "table" and info.storage.free_mb >= 0, "storage")
check(info.queue.failed == 1 and info.queue.done == 1, "queue counts")
check(#info.queue_errors == 1 and info.queue_errors[1]:find("Test Manga", 1, true)
    and info.queue_errors[1]:find("token=••••", 1, true), "queue error summary, redacted")
check(info.log_file == "crash.log" and info.log_file_bytes > 8192, "log file noted")
local none = LR.collect(app, { paths = { TMP .. "/nope.log" } })
check(none.log:find("no crash.log found", 1, true) and none.info.log_file == "none", "missing crash.log still sends info")
progress("PASS collect + redact")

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
row.cb()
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
progress("PASS settings flow")

os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
print(("logreport: %d checks passed"):format(checks))
os.exit(0)
