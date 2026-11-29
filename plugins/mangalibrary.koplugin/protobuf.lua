-- Minimal protobuf wire-format codec driven by schema tables.
--
-- Schema: PB.message(name, { { number, "field_name", type, repeated=bool, required=bool }, ... })
-- type is a scalar name or another message schema. Scalars:
--   "int32"  varint, negative values sign-extended to 10 bytes (kotlinx Int)
--   "int64"  varint as a Lua number when |v| < 2^53, else a decimal string
--   "int64s" varint always returned as a decimal string (64-bit ids)
--   "uint64" like int64 but unsigned
--   "sint32" / "sint64" zigzag varints
--   "bool", "string", "bytes", "float", "double",
--   "fixed32", "fixed64", "sfixed32", "sfixed64"
-- Repeated numeric fields are decoded packed or unpacked, encoded unpacked
-- (what kotlinx.serialization writes unless @ProtoPacked).
-- Unknown fields are kept verbatim in msg._unknown (list of raw records) and
-- written back on encode, so data from forks survives a round trip.
local ffi = require("ffi")
local bit = require("bit")

local PB = {}
local TWO53 = 9007199254740992
local u64 = ffi.typeof("uint64_t")
local i64 = ffi.typeof("int64_t")
local bytes_t = ffi.typeof("const uint8_t *")

local conv = ffi.new("union { float f; double d; uint32_t u32; uint8_t b[8]; }")
local LE = ffi.abi("le")

PB.UNKNOWN = "_unknown"

function PB.message(name, fields)
    local schema = { name = name, by_number = {}, fields = fields }
    for _, f in ipairs(fields) do
        local spec = { number = f[1], name = f[2], type = f[3],
            repeated = f.repeated or false, required = f.required or false }
        schema.by_number[spec.number] = spec
        f.spec = spec
    end
    table.sort(fields, function(a, b) return a[1] < b[1] end)
    return schema
end

-- ---------------------------------------------------------------- int64 utils
local function strip(s) return (tostring(s):gsub("U?LL$", "")) end

-- uint64 cdata -> value for a given signedness/representation
local function from_u64(v, kind)
    if kind == "uint64" then
        if v < 9007199254740992ULL then return tonumber(v) end
        return strip(v)
    end
    local s = ffi.cast(i64, v)
    if kind == "int64s" then return strip(s) end
    if s < 9007199254740992LL and s > -9007199254740992LL then return tonumber(s) end
    return strip(s)
end

-- decimal string (optionally negative) -> uint64 two's complement cdata
local function parse_decimal(s)
    s = tostring(s)
    local neg, digits = s:match("^%s*(%-?)(%d+)%s*$")
    assert(digits, "Invalid 64-bit integer: " .. s)
    local v = 0ULL
    for i = 1, #digits do v = v * 10ULL + (digits:byte(i) - 48) end
    if neg == "-" then v = ffi.cast(u64, -ffi.cast(i64, v)) end
    return v
end
PB.parse_decimal = parse_decimal

-- normalise any integer-ish value to a uint64 cdata (two's complement)
local function to_u64(v)
    local t = type(v)
    if t == "number" then
        assert(v == v and v ~= math.huge and v ~= -math.huge, "Invalid integer")
        v = v >= 0 and math.floor(v) or math.ceil(v)
        if v >= 0 then
            if v < TWO53 then return ffi.cast(u64, v) end
            return parse_decimal(string.format("%.0f", v))
        end
        return ffi.cast(u64, ffi.cast(i64, v))
    elseif t == "string" then
        return parse_decimal(v)
    elseif t == "cdata" then
        return ffi.cast(u64, v)
    elseif t == "boolean" then
        return v and 1ULL or 0ULL
    end
    error("Invalid integer value: " .. tostring(v))
end
PB.to_u64 = to_u64

--- Decimal string for any integer value (number, string, cdata).
function PB.int64_string(v)
    if v == nil then return nil end
    if type(v) == "number" and v >= 0 and v < TWO53 then return string.format("%.0f", v) end
    return strip(ffi.cast(i64, to_u64(v)))
end

-- ------------------------------------------------------------------- encoding
local char, floor = string.char, math.floor

local function varint_number(n) -- 0 <= n < 2^53
    if n < 128 then return char(n) end
    local out = {}
    while n >= 128 do
        out[#out + 1] = n % 128 + 128
        n = floor(n / 128)
    end
    out[#out + 1] = n
    return char(unpack(out))
end

local function varint_u64(v)
    local out = {}
    while v >= 128ULL do
        out[#out + 1] = tonumber(bit.bor(bit.band(v, 0x7FULL), 0x80ULL))
        v = bit.rshift(v, 7)
    end
    out[#out + 1] = tonumber(v)
    return char(unpack(out))
end

local function varint(v)
    if type(v) == "number" and v >= 0 and v < TWO53 and v == floor(v) then
        return varint_number(v)
    end
    return varint_u64(to_u64(v))
end
PB.varint = varint

local function zigzag(v, bits)
    local s = ffi.cast(i64, to_u64(v))
    local z = bit.bxor(bit.lshift(s, 1), bit.arshift(s, 63))
    if bits == 32 then z = bit.band(z, 0xFFFFFFFFLL) end
    return varint_u64(ffi.cast(u64, z))
end

local function le_bytes(n)
    local b = {}
    for i = 0, n - 1 do b[#b + 1] = conv.b[i] end
    if not LE then
        local r = {}
        for i = #b, 1, -1 do r[#r + 1] = b[i] end
        b = r
    end
    return char(unpack(b))
end

local function fixed32_u(v)
    conv.u32 = tonumber(bit.band(to_u64(v), 0xFFFFFFFFULL))
    return le_bytes(4)
end

local function fixed64_u(v)
    local x = to_u64(v)
    local out = {}
    for _ = 1, 8 do
        out[#out + 1] = tonumber(bit.band(x, 0xFFULL))
        x = bit.rshift(x, 8)
    end
    return char(unpack(out))
end

local WIRE = {
    int32 = 0, int64 = 0, int64s = 0, uint64 = 0, uint32 = 0, sint32 = 0, sint64 = 0,
    bool = 0, enum = 0,
    fixed64 = 1, sfixed64 = 1, double = 1,
    string = 2, bytes = 2,
    fixed32 = 5, sfixed32 = 5, float = 5,
}
PB.WIRE = WIRE

local function encode_scalar(kind, v)
    if kind == "string" or kind == "bytes" then
        v = tostring(v)
        return varint_number(#v) .. v
    elseif kind == "bool" then
        return v and "\1" or "\0"
    elseif kind == "float" then
        conv.f = v; return le_bytes(4)
    elseif kind == "double" then
        conv.d = v; return le_bytes(8)
    elseif kind == "fixed32" or kind == "sfixed32" then
        return fixed32_u(v)
    elseif kind == "fixed64" or kind == "sfixed64" then
        return fixed64_u(v)
    elseif kind == "sint32" then
        return zigzag(v, 32)
    elseif kind == "sint64" then
        return zigzag(v, 64)
    elseif kind == "uint32" then
        return varint(v)
    end
    return varint(v) -- int32 / int64 / int64s / uint64 / enum (negative => 10 bytes)
end

local DEFAULTS = { string = "", bytes = "", bool = false, float = 0, double = 0 }

local encode
local function encode_field(out, spec, v)
    local kind = spec.type
    if type(kind) == "table" then
        local body = encode(kind, v)
        out[#out + 1] = varint_number(spec.number * 8 + 2)
        out[#out + 1] = varint_number(#body)
        out[#out + 1] = body
    else
        local wire = WIRE[kind]
        assert(wire, "Unknown protobuf type " .. tostring(kind))
        out[#out + 1] = varint_number(spec.number * 8 + wire)
        out[#out + 1] = encode_scalar(kind, v)
    end
end

encode = function(schema, msg)
    local out = {}
    for _, f in ipairs(schema.fields) do
        local spec = f.spec
        local v = msg[spec.name]
        if spec.repeated then
            if v ~= nil then
                for _, item in ipairs(v) do encode_field(out, spec, item) end
            end
        else
            if v == nil and spec.required then
                v = type(spec.type) == "table" and {} or (DEFAULTS[spec.type] or 0)
            end
            if v ~= nil then encode_field(out, spec, v) end
        end
    end
    local unknown = msg[PB.UNKNOWN]
    if unknown then
        for _, raw in ipairs(unknown) do out[#out + 1] = raw end
    end
    return table.concat(out)
end
PB.encode = encode

--- Encode one field record (tag + payload) for streaming writers.
function PB.encode_record(number, schema_or_kind, value)
    local out = {}
    encode_field(out, { number = number, type = schema_or_kind }, value)
    return table.concat(out)
end

-- ------------------------------------------------------------------- decoding
-- Reader over a Lua string using an ffi pointer for speed.
local function read_varint(p, pos, stop)
    -- returns number (fast path) or uint64 cdata, new pos
    local result, shift = 0, 1
    local start = pos
    while true do
        if pos >= stop then error("Truncated protobuf varint", 0) end
        local b = p[pos]
        pos = pos + 1
        if pos - start > 7 then break end
        result = result + (b % 128) * shift
        if b < 128 then return result, pos end
        shift = shift * 128
    end
    -- slow path: more than 7 bytes, recompute exactly in 64 bits
    pos = start
    local v, s = 0ULL, 0
    while true do
        if pos >= stop then error("Truncated protobuf varint", 0) end
        local b = p[pos]
        pos = pos + 1
        if s < 64 then v = bit.bor(v, bit.lshift(ffi.cast(u64, bit.band(b, 0x7F)), s)) end
        if b < 128 then return v, pos end
        s = s + 7
        if s >= 70 then error("Malformed protobuf varint", 0) end
    end
end

local function num_value(raw, kind)
    -- raw is a number (< 2^49) or uint64 cdata
    if type(raw) == "number" then
        if kind == "int64s" then return string.format("%.0f", raw) end
        if kind == "bool" then return raw ~= 0 end
        return raw
    end
    if kind == "bool" then return raw ~= 0ULL end
    if kind == "int32" or kind == "enum" then
        return tonumber(ffi.cast("int32_t", bit.band(raw, 0xFFFFFFFFULL)))
    elseif kind == "uint32" then
        return tonumber(bit.band(raw, 0xFFFFFFFFULL))
    end
    return from_u64(raw, kind)
end

local function unzigzag(raw, bits)
    local v = ffi.cast(u64, raw)
    local s = ffi.cast(i64, bit.bxor(bit.rshift(v, 1), ffi.cast(u64, -ffi.cast(i64, bit.band(v, 1ULL)))))
    if bits == 32 then return tonumber(ffi.cast("int32_t", s)) end
    if s < 9007199254740992LL and s > -9007199254740992LL then return tonumber(s) end
    return strip(s)
end

local function read_fixed(p, pos, n)
    if LE then
        for i = 0, n - 1 do conv.b[i] = p[pos + i] end
    else
        for i = 0, n - 1 do conv.b[n - 1 - i] = p[pos + i] end
    end
end

local function fixed_value(p, pos, kind)
    if kind == "float" then
        read_fixed(p, pos, 4); return conv.f
    elseif kind == "double" then
        read_fixed(p, pos, 8); return conv.d
    elseif kind == "fixed32" then
        read_fixed(p, pos, 4); return conv.u32
    elseif kind == "sfixed32" then
        read_fixed(p, pos, 4); return tonumber(ffi.cast("int32_t", conv.u32))
    end
    local v = 0ULL
    for i = 7, 0, -1 do v = bit.bor(bit.lshift(v, 8), ffi.cast(u64, p[pos + i])) end
    return from_u64(v, kind == "fixed64" and "uint64" or "int64")
end

local function decode_scalar(p, pos, stop, wire, kind, s)
    if kind == "sint32" or kind == "sint64" then
        local raw; raw, pos = read_varint(p, pos, stop)
        return unzigzag(raw, kind == "sint32" and 32 or 64), pos
    end
    if wire == 0 then
        local raw; raw, pos = read_varint(p, pos, stop)
        return num_value(raw, kind), pos
    elseif wire == 5 then
        if pos + 4 > stop then error("Truncated protobuf fixed32", 0) end
        return fixed_value(p, pos, kind), pos + 4
    elseif wire == 1 then
        if pos + 8 > stop then error("Truncated protobuf fixed64", 0) end
        return fixed_value(p, pos, kind), pos + 8
    elseif wire == 2 then
        local len; len, pos = read_varint(p, pos, stop)
        if type(len) ~= "number" or pos + len > stop then error("Truncated protobuf field", 0) end
        return s:sub(pos + 1, pos + len), pos + len
    end
    error("Unexpected wire type " .. wire, 0)
end

local function skip_field(p, pos, stop, wire)
    if wire == 0 then
        local _; _, pos = read_varint(p, pos, stop); return pos
    elseif wire == 1 then
        pos = pos + 8
    elseif wire == 5 then
        pos = pos + 4
    elseif wire == 2 then
        local len; len, pos = read_varint(p, pos, stop)
        if type(len) ~= "number" then error("Truncated protobuf field", 0) end
        pos = pos + len
    else
        error("Unsupported protobuf wire type " .. wire, 0)
    end
    if pos > stop then error("Truncated protobuf field", 0) end
    return pos
end

local decode_range
decode_range = function(schema, s, p, pos, stop, depth)
    if depth > 64 then error("Protobuf nesting too deep", 0) end
    local msg = {}
    while pos < stop do
        local tag_start = pos
        local tag; tag, pos = read_varint(p, pos, stop)
        if type(tag) ~= "number" then error("Invalid protobuf tag", 0) end
        local number, wire = floor(tag / 8), tag % 8
        if number == 0 then error("Invalid protobuf field number 0", 0) end
        local spec = schema and schema.by_number[number]
        local kind = spec and spec.type
        if spec and type(kind) == "table" and wire == 2 then
            local len; len, pos = read_varint(p, pos, stop)
            if type(len) ~= "number" or pos + len > stop then error("Truncated protobuf message", 0) end
            local sub = decode_range(kind, s, p, pos, pos + len, depth + 1)
            pos = pos + len
            if spec.repeated then
                local list = msg[spec.name] or {}
                list[#list + 1] = sub
                msg[spec.name] = list
            elseif msg[spec.name] then
                -- protobuf merges repeated occurrences of a singular message
                for k, v in pairs(sub) do msg[spec.name][k] = v end
            else
                msg[spec.name] = sub
            end
        elseif spec and type(kind) ~= "table" and spec.repeated and wire == 2
            and WIRE[kind] ~= 2 then
            -- packed repeated scalars
            local len; len, pos = read_varint(p, pos, stop)
            if type(len) ~= "number" or pos + len > stop then error("Truncated packed field", 0) end
            local inner_stop = pos + len
            local list = msg[spec.name] or {}
            local w = WIRE[kind]
            while pos < inner_stop do
                local v; v, pos = decode_scalar(p, pos, inner_stop, w, kind, s)
                list[#list + 1] = v
            end
            msg[spec.name] = list
        elseif spec and type(kind) ~= "table" and (WIRE[kind] == wire) then
            local v; v, pos = decode_scalar(p, pos, stop, wire, kind, s)
            if spec.repeated then
                local list = msg[spec.name] or {}
                list[#list + 1] = v
                msg[spec.name] = list
            else
                msg[spec.name] = v
            end
        else
            pos = skip_field(p, pos, stop, wire)
            local unknown = msg[PB.UNKNOWN] or {}
            unknown[#unknown + 1] = s:sub(tag_start + 1, pos)
            msg[PB.UNKNOWN] = unknown
        end
    end
    if pos ~= stop then error("Protobuf message overruns its length", 0) end
    return msg
end

--- Decode `s` (a Lua string) with `schema`. Raises on malformed input.
function PB.decode(schema, s)
    assert(type(s) == "string", "protobuf input must be a string")
    local p = ffi.cast(bytes_t, s)
    return decode_range(schema, s, p, 0, #s, 0)
end

--- Iterate top-level field records without decoding: yields number, wire, start, stop
-- (0-based payload offsets for length-delimited fields).
function PB.records(s)
    local p = ffi.cast(bytes_t, s)
    local pos, stop = 0, #s
    return function()
        if pos >= stop then return nil end
        local tag; tag, pos = read_varint(p, pos, stop)
        local number, wire = floor(tag / 8), tag % 8
        local start = pos
        if wire == 2 then
            local len; len, start = read_varint(p, pos, stop)
            pos = start + len
            if pos > stop then error("Truncated protobuf field", 0) end
            return number, wire, start, pos
        end
        pos = skip_field(p, pos, stop, wire)
        return number, wire, start, pos
    end
end

return PB
