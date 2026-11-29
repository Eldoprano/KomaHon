-- Live "Send logs" upload from the KOReader desktop runtime: real HTTPS client
-- (http.lua, cacert.pem), a synthetic crash.log with fake secrets, the real
-- server. Not part of run.py; it stores one log on the server (deleted after
-- 30 days, or delete it from the hub). Prints only the returned code.
--
--   cd ~/Projects/koreader-refs/runtime/lib/koreader
--   MANGA_REPO=$REPO SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv $REPO/tools/manga-tests/logreport_live.lua $REPO
--
-- The endpoint comes from $MANGA_LIBRARY_LOG_URL or the plugin's
-- buildconfig.local.lua (log_url).
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-logreport-live"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local LR = dofile(HERE .. "logreport.lua")
local HTTP = dofile(HERE .. "http.lua")
local LuaSettings = require("luasettings")

local FAKE_KEY = "sk-live-test-FAKEKEY-0123456789"
local settings = LuaSettings:open(TMP .. "/mangalibrary.lua")
settings:saveSetting("syncyomi", { url = "https://sync.example.org/", api_key = FAKE_KEY })
local app = { VERSION = "live-test", settings = settings, library = {}, prefs = {},
    queue = { items = { { status = "failed", source_id = "test", manga = { title = "Live test" },
        chapter = { title = "Ch. 1" }, error = "HTTP 503 from cdn.example.org" } } },
    downloadDir = function() return TMP end }

local log = TMP .. "/crash.log"
local f = assert(io.open(log, "wb"))
f:write(os.date("%m/%d/%y-%H:%M:%S"), " INFO  KomaHon live log upload test\n")
f:write("WARN  sync failed for key ", FAKE_KEY, "\n")
f:write("WARN  GET https://example.org/x?token=FAKE-query-token&page=1\n")
f:write("END OF TEST LOG\n")
f:close()

local report = LR.collect(app, { paths = { log } })
assert(not report.log:find(FAKE_KEY, 1, true) and not report.log:find("FAKE-query-token", 1, true), "redaction failed")
print("[1/2] collected " .. #report.log .. " bytes, revision " .. tostring(report.info.revision)); io.stdout:flush()
local url = assert(LR.url(app), "Set MANGA_LIBRARY_LOG_URL or log_url in buildconfig.local.lua")
local res = LR.upload(HTTP.new(), report, url)
print("[2/2] uploaded: code " .. res.code .. " (expires " .. tostring(res.expires) .. ")"); io.stdout:flush()
print("LOG_CODE=" .. res.code)
os.exit(0)
