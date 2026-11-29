-- Phone login screen (ui/tracker_login.lua) with real KOReader widgets and a
-- mocked login relay: QR code shown, polling rounds, login saved, cancel,
-- failures, manual fallback. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite); int unsetenv(const char *name);]]
local BASE = "https://login.example.org/api/komahon/login"
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_LOGIN_URL", BASE, 1)

os.execute("rm -rf /tmp/mangalibrary-login-ui-test && mkdir -p /tmp/mangalibrary-login-ui-test")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-login-ui-test/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
local M = dofile(root .. "/tools/manga-tests/trackers_mock.lua")
local check = M.check
local Trackers = dofile(app.HERE .. "trackers/init.lua")
local messages = {}
app.message = function(_, text) messages[#messages + 1] = tostring(text) end
local SID = string.rep("K", 40)
local SESSION = { id = SID, code = "ABCD-EFGH", url = "https://login.example.org/api/komahon/login/ABCDEFGH",
    page = "https://login.example.org/api/komahon/login", expires_in = 600, interval = 3 }

-- The user's other tracker login must survive.
app.settings:saveSetting("trackers", { mal = { token = "users-own-mal-token", username = "me" } })
app:showTab("library")

local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end
local function qr(screen)
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and op.widget.image and op.widget.text == SESSION.url then return op.widget end
    end
end

-- Open the screen without its automatic start, with a fake clock for rounds.
local function open(id, script)
    local http = M.http(script)
    app.http_direct = http
    local s = app:open("tracker_login", { tracker = Trackers.get(id), no_autostart = true })
    s.ROUND_SECONDS = 6
    local clock = 1000
    local wait = s.Relay.wait
    s.Relay.wait = function(h, base, session, o)
        o.sleep = function(n) clock = clock + n end
        o.now = function() return clock end
        session.deadline = clock + 600
        return wait(h, base, session, o)
    end
    s.snapshots = {}
    local refresh = s.refresh
    s.refresh = function(self, ...)
        refresh(self, ...)
        self.snapshots[#self.snapshots + 1] = { phase = self.phase, opened = self.opened, text = strings(self), qr = qr(self) ~= nil }
    end
    return s, http
end

local function start_step(provider)
    return { url = BASE .. "/start", method = "POST", check = function(_, b) check(b.provider == provider, "start for " .. provider) end,
        body = SESSION }
end
local function poll(body) return { url = BASE .. "/poll", method = "POST", body = body } end

-- ------------------------------------------------------ AniList, end to end
local token = "eyJhbGciOiJSUzI1NiJ9.eyJleHAiOjE5MDAwMDAwMDB9.c2lnbmF0dXJlX2RhdGFfaGVyZQ"
local s, http = open("anilist", {
    start_step("anilist"),
    poll({ status = "pending", opened = false }), poll({ status = "pending", opened = false }),   -- round 1
    poll({ status = "pending", opened = true }), poll({ status = "pending", opened = true }),     -- round 2
    poll({ status = "done", provider = "anilist", access_token = token, expires_in = 31536000 }),
    { url = "https://graphql.anilist.co", body = { data = { Viewer = { id = 9, name = "kobo-reader",
        mediaListOptions = { scoreFormat = "POINT_100" } } } } },
})
check(s.mode == "phone" and s.relay_url == BASE, "relay configured: phone login is the default")
s:refresh()
check(s.snapshots[1].text:find("Show QR code", 1, true) and s.snapshots[1].text:find("Other ways to log in", 1, true),
    "idle screen offers the QR code and the manual way")
s:startPhone()
http:done()
local waiting
for _, snap in ipairs(s.snapshots) do if snap.phase == "waiting" then waiting = waiting or snap end end
check(waiting and waiting.qr, "QR code of the session URL drawn")
check(waiting.text:find("ABCD-EFGH", 1, true) and waiting.text:find("login.example.org/api/komahon/login", 1, true),
    "short code and typing address shown")
check(waiting.text:find("Waiting for your phone", 1, true) and waiting.text:find("Cancel", 1, true), "status line and Cancel")
local saw_opened = false
for _, snap in ipairs(s.snapshots) do
    if snap.opened and snap.text:find("Phone connected", 1, true) then saw_opened = true end
end
check(saw_opened, "status changes once the phone opened the link")
local all = app.settings:readSetting("trackers")
check(all.anilist and all.anilist.token == token and all.anilist.username == "kobo-reader" and all.anilist.via_relay,
    "AniList login saved like a manual one")
check(all.mal and all.mal.token == "users-own-mal-token", "other tracker login untouched")
check(messages[#messages]:find("Logged in to AniList as kobo-reader", 1, true), "success message")
check(app:top() ~= s and s.closed, "login screen closed")
check(not s.standby_blocked and not s.phone_job, "standby allowed again, no job left")

-- --------------------------------------------- cancel while waiting (MAL)
all.mal = nil; app.settings:saveSetting("trackers", all)
local s2
s2, http = open("mal", {
    start_step("mal"),
    { url = BASE .. "/poll", body = { status = "pending", opened = true }, check = function()
        -- The user taps Cancel during the first round.
        s2:stopPhone(); app:pop()
    end },
    poll({ status = "pending", opened = true }),
})
s2:startPhone()
http:done()
check(app.settings:readSetting("trackers").mal == nil, "cancelled: nothing saved")
check(s2.closed and not s2.session and not s2.standby_blocked, "cancelled: screen closed, session dropped")

-- ------------------------------------------------------- relay failures
local s3
s3, http = open("anilist", { { url = BASE .. "/start", code = 429,
    body = { status = "error", message = "Too many logins from here. Try again later." } } })
s3:startPhone()
local last = s3.snapshots[#s3.snapshots]
check(last.phase == nil and last.text:find("Too many logins", 1, true) and last.text:find("Try again", 1, true),
    "server refusal: message and Try again")
http:done()
s3.phone_error = nil
app.http_direct = M.http({ start_step("anilist"), poll({ status = "error", message = "The login was cancelled on AniList." }) })
s3:startPhone()
last = s3.snapshots[#s3.snapshots]
check(last.text:find("cancelled on AniList", 1, true), "declined on the phone: shown on the e-reader")
app.http_direct = M.http({ start_step("anilist"), poll({ status = "expired" }) })
s3:startPhone()
check(s3.snapshots[#s3.snapshots].text:find("expired", 1, true), "expired code: start again")

-- ------------------------------------------------------- manual fallback
s3:showManual()
local text = strings(s3)
check(s3.mode == "manual" and text:find("Log in with your phone instead", 1, true) and text:find("Paste access token", 1, true),
    "manual login still there, with a way back")
app:pop()

-- No relay in this build: the old screen only.
ffi.C.unsetenv("MANGA_LIBRARY_LOGIN_URL")
local Relay = dofile(app.HERE .. "trackers/relay.lua")
if not Relay.url(app.HERE) then
    local s4 = app:open("tracker_login", { tracker = Trackers.get("anilist") })
    check(s4.mode == "manual" and not strings(s4):find("with your phone", 1, true), "no relay: manual login only")
    app:pop()
end
ffi.C.setenv("MANGA_LIBRARY_LOGIN_URL", BASE, 1)
-- Kitsu: the phone gets the relay's login form; the wording says so.
local s5
s5, http = open("kitsu", {
    { url = BASE .. "/start", check = function(_, b) check(b.provider == "kitsu", "start for kitsu") end, body = SESSION },
    { url = BASE .. "/poll", body = { status = "pending", opened = false }, check = function()
        check(strings(s5):find("Enter your Kitsu login there", 1, true), "Kitsu: phone form wording")
        s5:stopPhone()
    end },
    poll({ status = "pending", opened = false }),  -- the rest of that round (inline in tests)
})
check(s5.mode == "phone", "Kitsu: phone login is offered")
s5:refresh()
check(strings(s5):find("not kept", 1, true), "Kitsu: idle screen says the password is not kept")
s5:startPhone()
http:done()
app:pop()
-- A tracker the server has not set up: straight to the manual login, and
-- remembered for this session.
local s6
s6, http = open("shikimori", { { url = BASE .. "/start", code = 503,
    body = { status = "error", message = "Shikimori login is not set up on this server." } } })
s6:startPhone()
http:done()
check(s6.mode == "manual" and strings(s6):find("Set client ID", 1, true) and not strings(s6):find("with your phone", 1, true),
    "not set up on the server: manual login")
app:pop()
local s7 = app:open("tracker_login", { tracker = Trackers.get("shikimori"), no_autostart = true })
check(s7.mode == "manual", "not set up: remembered for this session")
app:pop()
UIManager:forceRePaint()
print("tracker_login_ui: " .. M.count .. " checks passed")
os.exit(0)
