-- Streaming ZIP writer: stored entries, bounded memory, ZIP32 only.
local Zip = {}
local ok, bit = pcall(require, "bit")
local bxor, rshift
if ok then
    bxor, rshift = bit.bxor, bit.rshift
else
    -- Portable fallback for host tests; Kobo uses LuaJIT's fast bit library.
    bxor = function(a, b)
        local result, place = 0, 1
        while a > 0 or b > 0 do
            local x, y = a % 2, b % 2
            if x ~= y then result = result + place end
            a, b, place = math.floor(a / 2), math.floor(b / 2), place * 2
        end
        return result
    end
    rshift = function(a, n) return math.floor(a / 2 ^ n) end
end
local crc_table = {}
for i = 0, 255 do
    local c = i
    for _ = 1, 8 do
        c = c % 2 == 1 and bxor(rshift(c, 1), 0xedb88320) or rshift(c, 1)
    end
    crc_table[i] = c
end
local function update(crc, bytes)
    for i = 1, #bytes do
        crc = bxor(rshift(crc, 8), crc_table[bxor(crc, bytes:byte(i)) % 256])
    end
    return crc
end
local function finish(crc) return bxor(crc, 0xffffffff) % 4294967296 end
-- zlib's crc32 is the same CRC and ~50x faster than the Lua loop (which
-- made "Creating CBZ" take seconds on a Kobo). Same values either way.
do
    local ok_ffi, ffi = pcall(require, "ffi")
    local libz
    if ok_ffi and pcall(require, "ffi/zlib_h") then
        local ok_lib, lib = pcall(function() return ffi.loadlib and ffi.loadlib("z", 1) or ffi.load("z") end)
        if ok_lib then libz = lib end
    end
    if libz then
        local lua_update = update
        update = function(crc, bytes)
            if #bytes < 64 then return lua_update(crc, bytes) end
            local value = tonumber(libz.crc32(finish(crc), bytes, #bytes))
            return bxor(value, 0xffffffff)
        end
    end
end
function Zip.crc32(bytes) return finish(update(0xffffffff, bytes)) end
function Zip.fingerprint(path, max_bytes, guard)
    local f = assert(io.open(path, "rb"))
    local crc, size = 0xffffffff, 0
    local success, err = pcall(function()
        while true do
            if guard then guard() end
            local data = f:read(65536)
            if not data then break end
            size = size + #data
            assert(not max_bytes or size <= max_bytes, "Image exceeds the size limit")
            crc = update(crc, data)
        end
    end)
    f:close()
    if not success then error(err, 0) end
    return size, finish(crc)
end
local function le(value, bytes)
    local out = {}
    for i = 1, bytes do
        out[i] = string.char(value % 256)
        value = math.floor(value / 256)
    end
    return table.concat(out)
end
function Zip.write(path, entries, progress, guard)
    assert(#entries > 0 and #entries <= 65535, "Unsupported number of ZIP entries")
    local output = assert(io.open(path, "wb"))
    local position, central = 0, {}
    local function write(data)
        assert(output:write(data))
        position = position + #data
        assert(position < 4294967295, "Archive exceeds ZIP32 limit")
    end
    local success, err = pcall(function()
        for i, entry in ipairs(entries) do
            if progress and progress(i - 1, #entries) == false then error("Download cancelled") end
            local name = entry.name
            assert(type(name) == "string" and #name <= 65535 and not name:find("[/\\%z]"), "Unsafe ZIP entry name")
            local size, crc = Zip.fingerprint(entry.path, entry.max_bytes, guard)
            assert(size < 4294967295, "ZIP entry exceeds ZIP32 limit")
            if entry.size then assert(size == entry.size, "Page size changed while packaging") end
            if entry.crc then assert(crc == entry.crc, "Page checksum changed while packaging") end
            local offset = position
            -- DOS date 1980-01-01; names are ASCII and entries are uncompressed.
            local common = le(0, 2) .. le(0, 2) .. le(0, 2) .. le(33, 2)
                .. le(crc, 4) .. le(size, 4) .. le(size, 4) .. le(#name, 2)
            write("PK\003\004" .. le(20, 2) .. common .. le(0, 2) .. name)
            local input = assert(io.open(entry.path, "rb"))
            local copied, copy_crc = 0, 0xffffffff
            local copy_ok, copy_err = pcall(function()
                while true do
                    if guard then guard() end
                    local data = input:read(65536)
                    if not data then break end
                    copied = copied + #data
                    assert(copied <= size, "Page changed while packaging")
                    copy_crc = update(copy_crc, data)
                    write(data)
                end
            end)
            input:close()
            if not copy_ok then error(copy_err, 0) end
            assert(copied == size and finish(copy_crc) == crc, "Page changed while packaging")
            central[#central + 1] = "PK\001\002" .. le(20, 2) .. le(20, 2) .. common
                .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 4)
                .. le(offset, 4) .. name
        end
        local offset = position
        for _, header in ipairs(central) do write(header) end
        local size = position - offset
        write("PK\005\006" .. le(0, 2) .. le(0, 2) .. le(#entries, 2)
            .. le(#entries, 2) .. le(size, 4) .. le(offset, 4) .. le(0, 2))
        assert(output:flush())
    end)
    local closed, close_err = output:close()
    if not success then error(err, 0) end
    assert(closed, close_err)
end

-- An archive that grows in place: reading online shows the pages downloaded
-- so far, and writing all of them again for each new one took seconds on a
-- Kobo. `state` is what the last call returned (nil: start a new file).
-- `entries` maps a slot number to { path, name, max_bytes }: a new slot, or
-- a new content for one (the old bytes stay in the file, unlisted). The
-- directory lists the slots in ascending order. New data goes where the old
-- directory was, so a reader that has the file open keeps reading the
-- entries it knows from where they are.
function Zip.append(path, state, entries)
    local output = assert(io.open(path, state and "r+b" or "wb"))
    local new = { slots = {}, data_end = state and state.data_end or 0 }
    for slot, header in pairs(state and state.slots or {}) do new.slots[slot] = header end
    local position = new.data_end
    local function write(data)
        assert(output:write(data))
        position = position + #data
        assert(position < 4294967295, "Archive exceeds ZIP32 limit")
    end
    local success, err = pcall(function()
        assert(output:seek("set", position))
        local order = {}
        for slot in pairs(entries) do order[#order + 1] = slot end
        table.sort(order)
        for _, slot in ipairs(order) do
            local entry = entries[slot]
            local name = entry.name
            assert(type(name) == "string" and #name <= 65535 and not name:find("[/\\%z]"), "Unsafe ZIP entry name")
            local size, crc = Zip.fingerprint(entry.path, entry.max_bytes)
            assert(size < 4294967295, "ZIP entry exceeds ZIP32 limit")
            local offset = position
            local common = le(0, 2) .. le(0, 2) .. le(0, 2) .. le(33, 2)
                .. le(crc, 4) .. le(size, 4) .. le(size, 4) .. le(#name, 2)
            write("PK\003\004" .. le(20, 2) .. common .. le(0, 2) .. name)
            local input = assert(io.open(entry.path, "rb"))
            local copied = 0
            local copy_ok, copy_err = pcall(function()
                while true do
                    local data = input:read(65536)
                    if not data then break end
                    copied = copied + #data
                    assert(copied <= size, "Page changed while packaging")
                    write(data)
                end
            end)
            input:close()
            if not copy_ok then error(copy_err, 0) end
            assert(copied == size, "Page changed while packaging")
            new.slots[slot] = "PK\001\002" .. le(20, 2) .. le(20, 2) .. common
                .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 4)
                .. le(offset, 4) .. name
        end
        new.data_end = position
        local slots = {}
        for slot in pairs(new.slots) do slots[#slots + 1] = slot end
        table.sort(slots)
        assert(#slots > 0 and #slots <= 65535, "Unsupported number of ZIP entries")
        for _, slot in ipairs(slots) do write(new.slots[slot]) end
        write("PK\005\006" .. le(0, 2) .. le(0, 2) .. le(#slots, 2)
            .. le(#slots, 2) .. le(position - new.data_end, 4) .. le(new.data_end, 4) .. le(0, 2))
        assert(output:flush())
    end)
    local closed, close_err = output:close()
    if not success then error(err, 0) end
    assert(closed, close_err)
    return new
end
return Zip
