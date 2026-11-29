-- Restore from your phone end to end, device half: the plugin's real HTTP
-- client and phonebackup.lua against a local komahon-backend PocketBase.
-- Started by backup_e2e.py (which plays the phone); not part of run.py.
--
-- Prints "QR <url>" (with the key), "[round n] ..." while waiting, then
-- "SAVED <path>" and "AFTER <poll status>" once the upload was received.
local root = assert(arg[1], "Pass repository root")
local base = assert(os.getenv("MANGA_LIBRARY_BACKUP_URL"), "set MANGA_LIBRARY_BACKUP_URL")
local out = assert(os.getenv("BACKUP_OUT"), "set BACKUP_OUT")
local HERE = root .. "/plugins/mangalibrary.koplugin/"
local HTTP = dofile(HERE .. "http.lua")
local PB = dofile(HERE .. "phonebackup.lua")
local function say(line) io.stdout:write(line, "\n"); io.stdout:flush() end

assert(PB.url(HERE) == base, "drop address from the environment")
local http = HTTP.new()
local key = PB.newKey()
local s = PB.start(http, base)
say("QR " .. PB.qrUrl(s, key))
local r
for round = 1, 20 do
    r = PB.wait(http, base, s, { max_seconds = 4 })
    say("[round " .. round .. "] " .. r.status .. (r.opened and " opened" or ""))
    if r.status == "uploaded" then break end
end
assert(r.status == "uploaded", "no upload")
say("SAVED " .. PB.receive(http, base, s, key, out))
say("AFTER " .. PB.poll(http, base, s).status)
os.exit(0)
