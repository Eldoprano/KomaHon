-- Restore from your phone (phonebackup.lua): key, session calls, chunked
-- AES-256-GCM decryption with KOReader's libcrypto, mocked server. Run via run.py.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local M = dofile(repo .. "/tools/manga-tests/trackers_mock.lua")
local plugin, C = M.setup(repo)
local PB = dofile(plugin .. "phonebackup.lua")
local check, fails = M.check, M.fails
local BASE = "https://drop.example.org/api/komahon/backup"
local SID = string.rep("S", 40)
local TMP = os.tmpname(); os.remove(TMP); os.execute("mkdir -p " .. TMP)

-- ------------------------------------------------------------- address
local dir = TMP .. "/cfg/"; os.execute("mkdir -p " .. dir)
local function write(path, text) local f = assert(io.open(path, "wb")); f:write(text); f:close() end
write(dir .. "buildconfig.lua", "return {}")
if not os.getenv("MANGA_LIBRARY_BACKUP_URL") and not os.getenv("MANGA_LIBRARY_LOGIN_URL") then
    check(PB.url(dir) == nil, "no address without config")
    write(dir .. "buildconfig.local.lua", "return { login_url = 'https://drop.example.org/api/komahon/login' }")
    check(PB.url(dir) == BASE, "address next to the login relay")
    write(dir .. "buildconfig.local.lua", "return { backup_url = 'https://other.example.org/x/backup/' }")
    check(PB.url(dir) == "https://other.example.org/x/backup", "backup_url wins")
end
check(PB.valid_base("http://example.org/x") == nil and PB.valid_base("http://127.0.0.1:1/x") ~= nil, "http only for localhost")

-- ------------------------------------------------------------------ key
local k1, k2 = PB.newKey(), PB.newKey()
check(#k1 == 43 and k1:match("^[%w_%-]+$") and k1 ~= k2, "keys: 43 base64url chars, random")
check(PB.newKey(function(n) return string.rep("\255", n) end) == string.rep("_", 42) .. "8", "key encoding is base64url without padding")
fails(function() PB.newKey(function() return "short" end) end, "could not make a key", "short random refused")
check(PB.qrUrl({ url = BASE .. "/ABCD2345" }, k1) == BASE .. "/ABCD2345#k=" .. k1, "the key rides in the fragment")

-- --------------------------------------------------------------- session
local http = M.http({
    { url = BASE .. "/start", method = "POST", check = function(req) check(req.allow_http == false, "https only") end,
      body = { id = SID, code = "ABCD-2345", url = BASE .. "/ABCD2345", expires_in = 900, interval = 3, max_bytes = 20971520 } },
})
local s = PB.start(http, BASE)
check(s.id == SID and s.code == "ABCD-2345" and s.deadline == M.NOW + 905 and s.max_bytes == 20971520, "session parsed")
fails(function() PB.start(M.http({ { url = "/start", code = 429, body = { message = "Too many backups from here. Try again later." } } }), BASE) end,
    "Too many backups", "server message shown")
fails(function() PB.start(M.http({ { url = "/start", body = { id = "short", code = "A", url = "u" } } }), BASE) end,
    "invalid answer", "malformed session refused")

local clock = M.NOW
local function opts(extra)
    local o = { sleep = function(n) clock = clock + n end, now = function() return clock end }
    for k, v in pairs(extra or {}) do o[k] = v end
    return o
end
local function poll(body) return { url = BASE .. "/poll", method = "POST", body = body,
    check = function(_, b) check(b.id == SID, "poll sends the session id") end } end
http = M.http({ poll({ status = "pending", opened = false }), poll({ status = "pending", opened = true }), poll({ status = "uploaded", size = 99 }) })
check(PB.wait(http, BASE, s, opts()).size == 99, "wait until uploaded")
clock, s.deadline = M.NOW, M.NOW + 905
http = M.http({ poll({ status = "pending", opened = true }), poll({ status = "pending", opened = true }) })
local r = PB.wait(http, BASE, s, opts({ max_seconds = 6 }))
check(r.status == "pending" and r.opened, "a round returns the latest pending answer")
fails(function() PB.wait(M.http({ poll({ status = "expired" }) }), BASE, s, opts()) end, "expired", "expired code")

-- ------------------------------------------------------------ encryption
-- The phone's side (app.js does the same with WebCrypto).
local encrypt = dofile(repo .. "/tools/manga-tests/phonebackup_phone.lua").encrypt
local function sample(n)
    local t = { "\31\139\8\0" }
    local x = 12345
    for i = 1, n - 4 do x = (x * 1103515245 + 12345) % 2147483648; t[#t + 1] = string.char(x % 256) end
    return table.concat(t)
end
local function read(path) local f = io.open(path, "rb"); if not f then return nil end local d = f:read("*a"); f:close(); return d end

for _, n in ipairs({ 20, 65536, 65536 * 3 + 7, 300001 }) do
    local plain = sample(n)
    write(TMP .. "/up", encrypt(plain, k1, "ABCD2345"))
    PB.decrypt(TMP .. "/up", k1, "ABCD-2345", TMP .. "/out.tachibk")
    check(read(TMP .. "/out.tachibk") == plain, "decrypts " .. n .. " bytes in chunks")
end
check(read(TMP .. "/out.tachibk.enc") == nil, "no ciphertext left behind")
local plain = sample(100000)
write(TMP .. "/up", encrypt(plain, k1, "ABCD2345"))
fails(function() PB.decrypt(TMP .. "/up", k2, "ABCD-2345", TMP .. "/bad") end, "could not be decrypted", "wrong key refused")
check(read(TMP .. "/bad") == nil, "nothing kept after a failed decryption")
fails(function() PB.decrypt(TMP .. "/up", k1, "ZZZZ-2345", TMP .. "/bad") end, "could not be decrypted", "another session's upload refused")
local up = read(TMP .. "/up")
local i = #up - 200
write(TMP .. "/up2", up:sub(1, i - 1) .. (up:sub(i, i) == "A" and "B" or "A") .. up:sub(i + 1))
fails(function() PB.decrypt(TMP .. "/up2", k1, "ABCD-2345", TMP .. "/bad") end, "could not be decrypted", "tampered upload refused")
write(TMP .. "/up3", "KHB1:short:AAAA")
fails(function() PB.decrypt(TMP .. "/up3", k1, "ABCD-2345", TMP .. "/bad") end, "not a KomaHon backup", "wrong format refused")
write(TMP .. "/up4", encrypt("PK\3\4 a zip, not a backup", k1, "ABCD2345"))
fails(function() PB.decrypt(TMP .. "/up4", k1, "ABCD-2345", TMP .. "/bad") end, "not a Mihon backup", "non-gzip content refused")
check(read(TMP .. "/bad") == nil, "and not kept")

-- --------------------------------------------------------------- receive
local upload = encrypt(plain, k1, "ABCD2345")
s = { id = SID, code = "ABCD-2345" }
http = M.http({
    { url = BASE .. "/fetch", method = "GET", check = function(req)
        check(req.headers["X-KomaHon-Session"] == SID and req.path and req.max_bytes >= #upload, "fetch: secret in a header, to a file")
        write(req.path, upload)
    end, body = "" },
    { url = BASE .. "/done", method = "POST", check = function(_, b) check(b.id == SID, "then asks the server to delete it") end,
      body = { status = "deleted" } },
})
local out = PB.receive(http, BASE, s, k1, TMP .. "/phone.tachibk")
http:done()
check(read(out) == plain and read(TMP .. "/phone.tachibk.part") == nil, "received, decrypted, temporary file removed")
http = M.http({ { url = BASE .. "/fetch", check = function(req) write(req.path, upload) end, body = "" } })
fails(function() PB.receive(http, BASE, s, k2, TMP .. "/x.tachibk") end, "could not be decrypted", "a bad upload is not confirmed as done")
http:done()

os.execute("rm -rf " .. TMP)
print("phonebackup: " .. M.count .. " checks passed")
