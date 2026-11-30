-- "Upload from your phone" (ui/backup.lua → ui/backup_phone.lua) with real
-- KOReader widgets and a mocked backup drop: button shown, QR code with the
-- key in the fragment, polling, download + decryption, restore into the
-- library, cancel, failures. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite); int unsetenv(const char *name);]]
local BASE = "https://drop.example.org/api/komahon/backup"
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_BACKUP_URL", BASE, 1)

local TMP = "/tmp/mangalibrary-backup-phone-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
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
app.downloadDir = function() return TMP .. "/downloads" end
local M = dofile(root .. "/tools/manga-tests/trackers_mock.lua")
local check = M.check
local Phone = dofile(root .. "/tools/manga-tests/phonebackup_phone.lua")
local messages = {}
app.message = function(_, text) messages[#messages + 1] = tostring(text) end
local SID = string.rep("B", 40)
local SESSION = { id = SID, code = "WXYZ-2345", url = BASE .. "/WXYZ2345", expires_in = 900, interval = 3, max_bytes = 20971520 }
app:showTab("library")

local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end
local function qr_text(screen)
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and op.widget.image and type(op.widget.text) == "string" then return op.widget.text end
    end
end
local function read(path) local f = io.open(path, "rb"); if not f then return nil end local d = f:read("*a"); f:close(); return d end

-- A real Mihon backup, as the phone would pick it.
local Backup = dofile(app.HERE .. "backup.lua")
local backup_path = TMP .. "/phone.tachibk"
Backup.write(backup_path, { backupManga = { { source = 1234567890123, url = "/title/from-phone", title = "Sent From The Phone",
    favorite = true, chapters = { { url = "/c/1", name = "Chapter 1", chapterNumber = 1, read = true } } } } })
local plain = read(backup_path)
os.remove(backup_path)

-- ------------------------------------------------------- the entry point
local bs = app:open("backup", { mode = "restore" })
bs:refresh()
check(strings(bs):find("Upload from your phone", 1, true), "restore screen offers the phone upload")
bs:fromPhone()
check(app:top().name == "mangalibrary_backup_phone", "the button opens the phone screen")
app:pop()

-- Open the phone screen without its automatic start, with a fake clock.
local function open(script, on_file)
    app.http_direct = M.http(script)
    local s = app:open("backup_phone", { no_autostart = true, on_file = on_file })
    s.ROUND_SECONDS = 6
    local clock = 1000
    local wait = s.PB.wait
    s.PB.wait = function(h, base, session, o)
        o.sleep = function(n) clock = clock + n end
        o.now = function() return clock end
        session.deadline = clock + 900
        return wait(h, base, session, o)
    end
    s.snapshots = {}
    local refresh = s.refresh
    s.refresh = function(self, ...)
        refresh(self, ...)
        self.snapshots[#self.snapshots + 1] = { phase = self.phase, opened = self.opened, text = strings(self), qr = qr_text(self) }
    end
    return s, app.http_direct
end
local function poll(body) return { url = BASE .. "/poll", method = "POST", body = body,
    check = function(_, b) check(b.id == SID, "poll with the session id") end } end

-- ----------------------------------------------------- upload, end to end
local s, http
s, http = open({
    { url = BASE .. "/start", method = "POST", body = SESSION },
    poll({ status = "pending", opened = false }), poll({ status = "pending", opened = false }),  -- round 1
    poll({ status = "pending", opened = true }), poll({ status = "pending", opened = true }),    -- round 2
    poll({ status = "uploaded", size = 4321 }),
    { url = BASE .. "/fetch", method = "GET", check = function(req)
        check(req.headers["X-KomaHon-Session"] == SID, "fetch with the session secret")
        local f = assert(io.open(req.path, "wb")); f:write(Phone.encrypt(plain, s.key, "WXYZ2345")); f:close()
    end, body = "" },
    { url = BASE .. "/done", method = "POST", body = { status = "deleted" } },
}, function(path) bs:restore(path) end)
s:refresh()
check(s.snapshots[1].text:find("Show QR code", 1, true), "idle screen: Show QR code")
s:start()
http:done()
local waiting
for _, snap in ipairs(s.snapshots) do if snap.phase == "waiting" then waiting = waiting or snap end end
check(waiting and waiting.qr and waiting.qr:match("^" .. BASE:gsub("%p", "%%%0") .. "/WXYZ2345#k=[%w_%-]+$"),
    "QR code: the session page with the key in the fragment")
check(#waiting.qr:match("#k=(.*)") == 43, "256-bit key")
check(waiting.text:find("Waiting for your phone", 1, true) and waiting.text:find("Cancel", 1, true), "status line and Cancel")
local saw_opened, saw_receiving = false, false
for _, snap in ipairs(s.snapshots) do
    if snap.opened and snap.text:find("Phone connected", 1, true) then saw_opened = true end
    if snap.phase == "receiving" and snap.text:find("4 KB", 1, true) then saw_receiving = true end
end
check(saw_opened, "status changes once the phone opened the page")
check(saw_receiving, "download step shown with the size")
check(s.closed and app:top() == bs and not s.standby_blocked and not s.job and not s.key, "phone screen closed, key dropped")
-- A Mihon source becomes a source of the Suwayomi server (the default one here).
local found = app.library["suwayomi:1234567890123:/title/from-phone"]
check(found and found.favorite, "backup restored into the library")
check(table.concat(bs.log, "\n"):find("Added 1 manga", 1, true), "restore report shown")
local saved
for name in require("libs/libkoreader-lfs").dir(TMP .. "/downloads/backups") do
    if name:match("^from_phone_.*%.tachibk$") then saved = name end
    check(not name:match("%.part$") and not name:match("%.enc$"), "no temporary file left: " .. name)
end
check(saved and read(TMP .. "/downloads/backups/" .. saved) == plain, "decrypted backup kept in the backups folder")
app:pop()

-- ---------------------------------------------------- cancel while waiting
local s2
s2, http = open({
    { url = BASE .. "/start", body = SESSION },
    { url = BASE .. "/poll", body = { status = "pending", opened = true }, check = function() s2:stop(); app:pop() end },
    poll({ status = "pending", opened = true }),  -- the rest of that round (inline in tests)
})
s2:start()
http:done()
check(s2.closed and not s2.session and not s2.key and not s2.standby_blocked, "cancelled: screen closed, session dropped")

-- ----------------------------------------------------------------- failures
local s3
s3, http = open({ { url = BASE .. "/start", code = 429, body = { status = "error", message = "Too many backups from here. Try again later." } } })
s3:start()
local last = s3.snapshots[#s3.snapshots]
check(last.phase == nil and last.text:find("Too many backups", 1, true) and last.text:find("Try again", 1, true),
    "server refusal: message and Try again")
http:done()
app.http_direct = M.http({ { url = BASE .. "/start", body = SESSION }, poll({ status = "expired" }) })
s3:start()
check(s3.snapshots[#s3.snapshots].text:find("expired", 1, true), "expired code: start again")
local restored = false
s3.on_file = function() restored = true end
app.http_direct = M.http({
    { url = BASE .. "/start", body = SESSION }, poll({ status = "uploaded", size = 10 }),
    { url = BASE .. "/fetch", check = function(req)
        local f = assert(io.open(req.path, "wb")); f:write(Phone.encrypt(plain, s3.key, "OTHER123")); f:close()
    end, body = "" },
})
s3:start()
app.http_direct:done()
check(s3.snapshots[#s3.snapshots].text:find("could not be decrypted", 1, true) and not restored and not s3.closed,
    "upload that does not decrypt: error, nothing restored")
app:pop()

-- No drop server in this build: no button.
ffi.C.unsetenv("MANGA_LIBRARY_BACKUP_URL")
if not dofile(app.HERE .. "phonebackup.lua").url(app.HERE) then
    local b2 = app:open("backup", { mode = "restore" })
    b2:refresh()
    check(not strings(b2):find("from your phone", 1, true), "no server: no phone upload")
    app:pop()
end
app:pop()
UIManager:forceRePaint()
os.execute("rm -rf " .. TMP)
print("backup_phone_ui: " .. M.count .. " checks passed")
os.exit(0)
