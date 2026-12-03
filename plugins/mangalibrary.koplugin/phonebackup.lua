-- "Restore from your phone": client for komahon-backend's backup drop.
-- No UI here, so tests load it directly.
--
-- The e-reader makes a random 256-bit key and shows the QR code
-- <session url>#k=<key>. The phone page encrypts the chosen Mihon backup in the
-- browser (AES-256-GCM, the session code as additional data) and uploads only
-- the ciphertext; the URL fragment, and so the key, never reaches the server.
-- The e-reader polls, downloads the upload to a file, decrypts it in chunks
-- with KOReader's libcrypto (ffi/crypto_h), checks it is gzip (Mihon backups
-- are), and then asks the server to delete it.
--
--   local key = PhoneBackup.newKey()
--   local s = PhoneBackup.start(http, base)          -- {id, code, url, ...}
--   show_qr(PhoneBackup.qrUrl(s, key))
--   PhoneBackup.wait(http, base, s)                  -- until "uploaded"
--   PhoneBackup.receive(http, base, s, key, path)    -- fetch, decrypt, delete
--
-- s.id and the key are secrets: never log them.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "trackers/common.lua")

local PB = {}
PB.NAME = "Phone backup"
PB.MAX_PLAIN = 20 * 1024 * 1024
local MAX_UPLOAD = math.ceil((PB.MAX_PLAIN + 16) / 3) * 4 + 64
local CHUNK = 64 * 1024  -- multiple of 4 (base64) and of 16

local function fail(msg) C.fail(PB.NAME, msg) end

-- ---------------------------------------------------------------- address
local function valid_base(v)
    if type(v) ~= "string" then return nil end
    v = v:gsub("/+$", "")
    if v:match("^https://[^%s/]+%.[^%s/]+") and not v:find("%s") then return v end
    if v:match("^http://127%.0%.0%.1[:/]") or v:match("^http://localhost[:/]") then return v end
    return nil
end
PB.valid_base = valid_base

--- Backup drop address: $MANGA_LIBRARY_BACKUP_URL, `backup_url` in the build
-- config, or next to the login relay (`login_url` ending in /login).
function PB.url(plugin_dir)
    local env = valid_base(os.getenv("MANGA_LIBRARY_BACKUP_URL"))
    if env then return env end
    local cfg = {}
    for _, name in ipairs({ "buildconfig.lua", "buildconfig.local.lua" }) do
        local ok, t = pcall(dofile, (plugin_dir or HERE) .. name)
        if ok and type(t) == "table" then for k, v in pairs(t) do cfg[k] = v end end
    end
    if valid_base(cfg.backup_url) then return valid_base(cfg.backup_url) end
    local login = valid_base(os.getenv("MANGA_LIBRARY_LOGIN_URL")) or valid_base(cfg.login_url)
    if login and login:match("/login$") then return (login:gsub("/login$", "/backup")) end
    return nil
end

-- ------------------------------------------------------------------- key
local mime = require("mime")

local function b64url(bytes)
    return (mime.b64(bytes):gsub("+", "-"):gsub("/", "_"):gsub("=", ""))
end

--- 32 random bytes from the kernel, base64url (43 characters).
function PB.newKey(random)
    local bytes = random and random(32)
    if not bytes then
        local f = io.open("/dev/urandom", "rb")
        if not f then fail("this device has no random number source") end
        bytes = f:read(32)
        f:close()
    end
    if type(bytes) ~= "string" or #bytes ~= 32 then fail("could not make a key") end
    return b64url(bytes)
end

local function key_bytes(key)
    if type(key) ~= "string" or not key:match("^[%w_%-]+$") or #key ~= 43 then fail("invalid key") end
    local s = key:gsub("-", "+"):gsub("_", "/") .. "="
    local raw = mime.unb64(s)
    if type(raw) ~= "string" or #raw ~= 32 then fail("invalid key") end
    return raw
end

function PB.qrUrl(session, key) return session.url .. "#k=" .. key end

-- ------------------------------------------------------------- transport
local function post(http, base, path, body)
    local ok, res = pcall(http.request, http, {
        url = base .. path, method = "POST", full = true,
        headers = { ["Content-Type"] = "application/json", Accept = "application/json" },
        body = C.encode(body), max_bytes = 64 * 1024,
        ok_codes = { 200, 400, 404, 409, 429, 500, 503 },
        allow_http = base:match("^http://") ~= nil,
        user_agent = C.USER_AGENT,
    })
    if not ok then fail(C.safe_error(res)) end
    local code = tonumber(res.code) or 200
    local data = C.decode(res.body)
    if type(data) ~= "table" then fail("the server sent an invalid answer (HTTP " .. code .. ")") end
    if code ~= 200 then
        local msg = C.str(data.message)
        fail(msg and msg:sub(1, 200) or ("HTTP " .. code .. " from the server"))
    end
    return data
end

function PB.start(http, base)
    local s = post(http, base, "/start", {})
    if not (C.str(s.id) and s.id:match("^%w+$") and #s.id == 40 and C.str(s.code) and C.str(s.url)) then
        fail("the server sent an invalid answer")
    end
    local expires_in = math.max(30, math.min(C.int(s.expires_in) or 900, 3600))
    return {
        id = s.id, code = s.code, url = s.url,
        expires_in = expires_in, deadline = C.now() + expires_in + 5,
        interval = math.max(2, math.min(C.int(s.interval) or 3, 30)),
        max_bytes = math.min(C.int(s.max_bytes) or PB.MAX_PLAIN, PB.MAX_PLAIN),
    }
end

--- {status = "pending", opened} | {status = "uploaded", size} | {status = "expired"}
function PB.poll(http, base, session)
    local r = post(http, base, "/poll", { id = session.id })
    local status = C.str(r.status)
    if status == "uploaded" then return { status = "uploaded", size = C.int(r.size) } end
    if status == "pending" then return { status = "pending", opened = r.opened == true } end
    return { status = "expired" }
end

--- Polls until the phone uploaded (or the session ran out); runs in a
-- background job. With opts.max_seconds it returns the last "pending"
-- answer after that long (one round per fork, as for the phone login).
function PB.wait(http, base, session, opts)
    opts = opts or {}
    local socket_ok, socket = pcall(require, "socket")
    local sleep = opts.sleep or function(s) if socket_ok then socket.sleep(s) end end
    local now = opts.now or C.now
    local started = now()
    local deadline = session.deadline or (started + session.expires_in + 5)
    local failures, last = 0, { status = "pending", opened = false }
    while true do
        sleep(session.interval)
        local ok, r = pcall(PB.poll, http, base, session)
        if ok then
            failures = 0
            if r.status == "uploaded" then return r end
            if r.status == "expired" then fail("the code expired; start again") end
            last = r
        else
            failures = failures + 1
            if failures >= 10 or (opts.max_seconds and now() - started >= 2 * opts.max_seconds) then error(r, 0) end
        end
        if now() > deadline then fail("the code expired; start again") end
        if opts.max_seconds and now() - started >= opts.max_seconds and failures == 0 then return last end
    end
end

-- ------------------------------------------------------------- decryption
local crypto
local function lib()
    if crypto then return crypto end
    local ffi = require("ffi")
    require("ffi/crypto_h")
    pcall(ffi.cdef, [[
        const EVP_CIPHER *EVP_aes_256_gcm(void);
        int EVP_CIPHER_CTX_ctrl(EVP_CIPHER_CTX *ctx, int type, int arg, void *ptr);
    ]])
    local ok, l = pcall(ffi.loadlib, "crypto", "57")
    if not ok then fail("this KOReader has no AES support") end
    crypto = { ffi = ffi, C = l }
    return crypto
end
local EVP_CTRL_GCM_SET_IVLEN, EVP_CTRL_GCM_SET_TAG = 0x9, 0x11

local function file_size(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local n = f:seek("end")
    f:close()
    return n
end

-- "KHB1:<iv b64>:<ciphertext+tag b64>" -> iv, and the binary ciphertext+tag
-- written to bin_path (decoded in chunks: no copy of the whole file in memory).
local function unpack_upload(path, bin_path)
    local f = assert(io.open(path, "rb"))
    local head = f:read(22) or ""
    local iv64 = head:match("^KHB1:([%w+/]+):$")
    if not iv64 or #iv64 ~= 16 then f:close(); fail("the upload is not a KomaHon backup") end
    local iv = mime.unb64(iv64)
    local out = assert(io.open(bin_path, "wb"))
    while true do
        local chunk = f:read(CHUNK)
        if not chunk then break end
        if chunk:find("[^%w+/=]") then f:close(); out:close(); fail("the upload is damaged") end
        local raw = mime.unb64(chunk)
        if raw then out:write(raw) end
    end
    f:close()
    out:close()
    return iv
end

--- Decrypts the downloaded upload into out_path. Fails (and removes
-- out_path) when the key, the code or the data do not match.
function PB.decrypt(upload_path, key, code, out_path)
    local L = lib()
    local ffi, libc = L.ffi, L.C
    local bin_path = out_path .. ".enc"
    local ok, err = pcall(function()
        local iv = unpack_upload(upload_path, bin_path)
        if #iv ~= 12 then fail("the upload is damaged") end
        local total = file_size(bin_path) or 0
        if total < 17 then fail("the upload is damaged") end
        local data_len = total - 16
        local kb = key_bytes(key)
        local aad = "komahon-backup:" .. tostring(code):gsub("[^%w]", "")
        local ctx = libc.EVP_CIPHER_CTX_new()
        if ctx == nil then fail("out of memory") end
        local outl = ffi.new("int[1]")
        local buf = ffi.new("unsigned char[?]", CHUNK + 32)
        local fin = assert(io.open(bin_path, "rb"))
        local out = assert(io.open(out_path, "wb"))
        local function done_(e)
            libc.EVP_CIPHER_CTX_free(ctx)
            fin:close(); out:close()
            if e then error(e, 0) end
        end
        local good = libc.EVP_DecryptInit_ex(ctx, libc.EVP_aes_256_gcm(), nil, nil, nil) == 1
            and libc.EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_IVLEN, 12, nil) == 1
            and libc.EVP_DecryptInit_ex(ctx, nil, nil, kb, iv) == 1
            and libc.EVP_DecryptUpdate(ctx, nil, outl, aad, #aad) == 1
        if not good then done_(PB.NAME .. ": decryption could not start") end
        local left = data_len
        while left > 0 do
            local chunk = fin:read(math.min(CHUNK, left))
            if not chunk or #chunk == 0 then done_(PB.NAME .. ": the upload is damaged") end
            left = left - #chunk
            if libc.EVP_DecryptUpdate(ctx, buf, outl, chunk, #chunk) ~= 1 then done_(PB.NAME .. ": the upload is damaged") end
            out:write(ffi.string(buf, outl[0]))
        end
        local tag = fin:read(16)
        if not tag or #tag ~= 16 then done_(PB.NAME .. ": the upload is damaged") end
        local tagbuf = ffi.new("unsigned char[16]")
        ffi.copy(tagbuf, tag, 16)
        if libc.EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_SET_TAG, 16, tagbuf) ~= 1
            or libc.EVP_DecryptFinal_ex(ctx, buf, outl) ~= 1 then
            done_(PB.NAME .. ": the backup could not be decrypted (wrong code or damaged upload)")
        end
        done_()
    end)
    os.remove(bin_path)
    if not ok then
        os.remove(out_path)
        error(err, 0)
    end
    local f = io.open(out_path, "rb")
    local magic = f and f:read(2)
    if f then f:close() end
    if magic ~= "\31\139" then
        os.remove(out_path)
        fail("the uploaded file is not a Mihon backup")
    end
    return out_path
end

local function kb(n)
    return n >= 1048576 and string.format("%.1f MB", n / 1048576) or (math.max(1, math.floor(n / 1024)) .. " KB")
end

--- How far PB.receive(..., out_path) is, read from the files it writes (the
-- download runs in another process). total: the upload's size when known.
-- Returns text, fraction (nil when unknown).
function PB.progress(out_path, total)
    local part, enc = file_size(out_path .. ".part"), file_size(out_path .. ".enc")
    if enc then
        local plain = file_size(out_path) or 0
        return "Decrypting…", math.min(1, plain / math.max(1, enc - 16))
    end
    if part and total and total > 0 and part < total then
        return "Downloading " .. kb(part) .. " of " .. kb(total), part / total
    end
    if part and not total then return "Downloading " .. kb(part), nil end
    if part then return "Decrypting…", nil end
    return "Starting…", nil
end
PB.kb = kb

--- Downloads, decrypts and saves the upload as out_path, then asks the
-- server to delete it. Returns out_path.
function PB.receive(http, base, session, key, out_path)
    local part = out_path .. ".part"
    local ok, err = pcall(http.request, http, {
        url = base .. "/fetch", method = "GET", path = part,
        headers = { ["X-KomaHon-Session"] = session.id },
        max_bytes = MAX_UPLOAD, ok_codes = { 200 },
        allow_http = base:match("^http://") ~= nil, user_agent = C.USER_AGENT,
    })
    if not ok then
        os.remove(part)
        fail(C.safe_error(err))
    end
    local dok, derr = pcall(PB.decrypt, part, key, session.code, out_path)
    os.remove(part)
    if not dok then error(derr, 0) end
    -- Delete it on the server now (it also expires on its own).
    pcall(post, http, base, "/done", { id = session.id })
    return out_path
end

return PB
