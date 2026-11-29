-- gzip/zlib inflate and gzip deflate through LuaJIT ffi + the system libz.
-- Whole-buffer API, internally streamed in 256 KiB chunks so multi-MB
-- backups never need one giant output buffer guess.
local ffi = require("ffi")

local Gzip = {}

if not pcall(ffi.typeof, "mlgz_stream") then
    ffi.cdef[[
typedef struct mlgz_stream_s {
    const unsigned char *next_in;
    unsigned int avail_in;
    unsigned long total_in;
    unsigned char *next_out;
    unsigned int avail_out;
    unsigned long total_out;
    const char *msg;
    void *state;
    void *zalloc;
    void *zfree;
    void *opaque;
    int data_type;
    unsigned long adler;
    unsigned long reserved;
} mlgz_stream;
]]
end

local function declare(decl)
    -- Another module may already have declared the same zlib symbol.
    pcall(ffi.cdef, decl)
end
declare("const char *zlibVersion(void);")
declare("int inflateInit2_(mlgz_stream *strm, int windowBits, const char *version, int stream_size);")
declare("int inflate(mlgz_stream *strm, int flush);")
declare("int inflateEnd(mlgz_stream *strm);")
declare("int inflateReset(mlgz_stream *strm);")
declare("int deflateInit2_(mlgz_stream *strm, int level, int method, int windowBits, int memLevel, int strategy, const char *version, int stream_size);")
declare("int deflate(mlgz_stream *strm, int flush);")
declare("int deflateEnd(mlgz_stream *strm);")

local libz
do
    local loaders = {
        function() return ffi.loadlib and ffi.loadlib("z", 1) end,
        function() return ffi.load("z") end,
        function() return ffi.load("libz.so.1") end,
    }
    for _, fn in ipairs(loaders) do
        local ok, lib = pcall(fn)
        if ok and lib then libz = lib; break end
    end
    assert(libz, "zlib (libz) not available")
end

local Z_OK, Z_STREAM_END, Z_BUF_ERROR = 0, 1, -5
local Z_NO_FLUSH, Z_FINISH = 0, 4
local CHUNK = 256 * 1024
Gzip.MAX_OUTPUT = 512 * 1024 * 1024

local function new_stream()
    return ffi.new("mlgz_stream")
end

function Gzip.is_gzip(data)
    return type(data) == "string" and #data >= 2 and data:byte(1) == 0x1f and data:byte(2) == 0x8b
end

--- Inflate gzip or zlib data (auto-detected). Concatenated gzip members are
-- joined, as gunzip does. `max_bytes` bounds the output (zip-bomb guard).
function Gzip.inflate(data, max_bytes)
    assert(type(data) == "string", "inflate expects a string")
    max_bytes = max_bytes or Gzip.MAX_OUTPUT
    local strm = new_stream()
    local version = libz.zlibVersion()
    -- 15 + 32: automatic gzip/zlib header detection
    local rc = libz.inflateInit2_(strm, 15 + 32, version, ffi.sizeof(strm))
    if rc ~= Z_OK then error("inflateInit failed: " .. rc, 0) end
    local out_buf = ffi.new("unsigned char[?]", CHUNK)
    local pieces, total = {}, 0
    local input = ffi.cast("const unsigned char *", data)
    strm.next_in, strm.avail_in = input, #data
    local ok, err = pcall(function()
        while true do
            strm.next_out, strm.avail_out = out_buf, CHUNK
            rc = libz.inflate(strm, Z_NO_FLUSH)
            local produced = CHUNK - strm.avail_out
            if produced > 0 then
                total = total + produced
                if total > max_bytes then error("Decompressed data exceeds size limit", 0) end
                pieces[#pieces + 1] = ffi.string(out_buf, produced)
            end
            if rc == Z_STREAM_END then
                -- another gzip member may follow (skip trailing zero padding)
                local rest = strm.avail_in
                if rest == 0 then break end
                local nxt = strm.next_in
                if nxt[0] ~= 0x1f or (rest > 1 and nxt[1] ~= 0x8b) then break end
                if libz.inflateReset(strm) ~= Z_OK then error("inflateReset failed", 0) end
            elseif rc == Z_BUF_ERROR then
                if strm.avail_in == 0 and produced == 0 then
                    error("Truncated compressed data", 0)
                end
            elseif rc ~= Z_OK then
                local msg = strm.msg ~= nil and ffi.string(strm.msg) or tostring(rc)
                error("Corrupt compressed data: " .. msg, 0)
            elseif strm.avail_in == 0 and produced == 0 then
                error("Truncated compressed data", 0)
            end
        end
    end)
    libz.inflateEnd(strm)
    if not ok then error(err, 0) end
    -- keep `data` referenced until here (input points into it)
    local _ = #data
    return table.concat(pieces)
end

--- Gzip-compress `data` (level 1..9, default 6). Returns a gzip member.
function Gzip.deflate(data, level)
    assert(type(data) == "string", "deflate expects a string")
    local strm = new_stream()
    -- 15 + 16: gzip wrapper; method 8 = Z_DEFLATED; memLevel 8; default strategy
    local rc = libz.deflateInit2_(strm, level or 6, 8, 15 + 16, 8, 0,
        libz.zlibVersion(), ffi.sizeof(strm))
    if rc ~= Z_OK then error("deflateInit failed: " .. rc, 0) end
    local out_buf = ffi.new("unsigned char[?]", CHUNK)
    local pieces = {}
    strm.next_in, strm.avail_in = ffi.cast("const unsigned char *", data), #data
    local ok, err = pcall(function()
        while true do
            strm.next_out, strm.avail_out = out_buf, CHUNK
            rc = libz.deflate(strm, Z_FINISH)
            local produced = CHUNK - strm.avail_out
            if produced > 0 then pieces[#pieces + 1] = ffi.string(out_buf, produced) end
            if rc == Z_STREAM_END then break end
            if rc ~= Z_OK and rc ~= Z_BUF_ERROR then error("deflate failed: " .. rc, 0) end
        end
    end)
    libz.deflateEnd(strm)
    if not ok then error(err, 0) end
    local _ = #data
    return table.concat(pieces)
end

--- Inflate only when the data starts with the gzip magic.
function Gzip.maybe_inflate(data, max_bytes)
    if Gzip.is_gzip(data) then return Gzip.inflate(data, max_bytes) end
    return data
end

function Gzip.read_file(path, max_bytes)
    local f, err = io.open(path, "rb")
    if not f then error("Cannot open " .. tostring(path) .. ": " .. tostring(err), 0) end
    local data = f:read("*a")
    f:close()
    return Gzip.maybe_inflate(data, max_bytes)
end

function Gzip.write_file(path, data, level)
    local tmp = path .. ".part"
    local f, err = io.open(tmp, "wb")
    if not f then error("Cannot write " .. tostring(path) .. ": " .. tostring(err), 0) end
    local ok, werr = f:write(Gzip.deflate(data, level))
    local closed = f:close()
    if not ok or not closed then
        os.remove(tmp)
        error("Storage write failed: " .. tostring(werr), 0)
    end
    os.remove(path)
    assert(os.rename(tmp, path))
end

return Gzip
