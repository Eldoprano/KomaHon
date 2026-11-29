-- The phone's side of "Restore from your phone" for tests: what the page's
-- app.js does with WebCrypto, done with KOReader's libcrypto.
--   encrypt(plain, key_b64url, code_without_dash) -> upload text "KHB1:<iv>:<ct+tag>"
local ffi = require("ffi")
local mime = require("mime")
require("ffi/crypto_h")
pcall(ffi.cdef, [[
    const EVP_CIPHER *EVP_aes_256_gcm(void);
    int EVP_CIPHER_CTX_ctrl(EVP_CIPHER_CTX *ctx, int type, int arg, void *ptr);
    int EVP_EncryptInit_ex(EVP_CIPHER_CTX *, const EVP_CIPHER *, ENGINE *, const unsigned char *, const unsigned char *);
    int EVP_EncryptUpdate(EVP_CIPHER_CTX *, unsigned char *, int *, const unsigned char *, int);
    int EVP_EncryptFinal_ex(EVP_CIPHER_CTX *, unsigned char *, int *);
]])
local L = ffi.loadlib("crypto", "57")
local P = {}
function P.raw_key(key) return mime.unb64((key:gsub("-", "+"):gsub("_", "/")) .. "=") end
function P.encrypt(plain, key, code, iv)
    iv = iv or string.rep("\3", 12)
    local ctx = L.EVP_CIPHER_CTX_new()
    local outl = ffi.new("int[1]")
    local out = ffi.new("unsigned char[?]", #plain + 32)
    assert(L.EVP_EncryptInit_ex(ctx, L.EVP_aes_256_gcm(), nil, nil, nil) == 1)
    assert(L.EVP_CIPHER_CTX_ctrl(ctx, 0x9, 12, nil) == 1)               -- EVP_CTRL_GCM_SET_IVLEN
    assert(L.EVP_EncryptInit_ex(ctx, nil, nil, P.raw_key(key), iv) == 1)
    local aad = "komahon-backup:" .. code
    assert(L.EVP_EncryptUpdate(ctx, nil, outl, aad, #aad) == 1)
    assert(L.EVP_EncryptUpdate(ctx, out, outl, plain, #plain) == 1)
    local ct = ffi.string(out, outl[0])
    assert(L.EVP_EncryptFinal_ex(ctx, out, outl) == 1)
    local tag = ffi.new("unsigned char[16]")
    assert(L.EVP_CIPHER_CTX_ctrl(ctx, 0x10, 16, tag) == 1)              -- EVP_CTRL_GCM_GET_TAG
    L.EVP_CIPHER_CTX_free(ctx)
    return "KHB1:" .. mime.b64(iv) .. ":" .. mime.b64(ct .. ffi.string(tag, 16))
end
return P
