-- Old "volume" CBZs: earlier versions joined several downloaded chapters
-- into one file for Kobo's own reader (pages stored as
-- "001 - Egg 1/0001.jpg", "002 - Egg 2/0001.jpg", ...), and every chapter's
-- download record points at that file with `volume_member` = its folder
-- label. Nothing makes them any more. To read such a chapter as a chapter
-- of its own, its pages are copied (as they are, no recompression) into a
-- CBZ of its own; the folders in the volume's ZIP directory are the
-- chapter boundaries.
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end
local LegacyVolume = { MAX_BYTES = 2 * 1024 * 1024 * 1024 - 1, MAX_DIRECTORY = 4 * 1024 * 1024 }

local function u16(s, p)
    local a, b = s:byte(p, p + 1)
    assert(b, "Truncated ZIP field")
    return a + b * 256
end
local function u32(s, p)
    return u16(s, p) + u16(s, p + 2) * 65536
end
local function le(n, width)
    local bytes = {}
    for i = 1, width do bytes[i], n = string.char(n % 256), math.floor(n / 256) end
    return table.concat(bytes)
end
local function read_at(f, pos, len)
    assert(f:seek("set", pos), "Cannot seek in CBZ")
    local value = f:read(len)
    assert(value and #value == len, "Truncated CBZ")
    return value
end
local function is_image(name)
    local n = name:lower()
    return n:match("%.(jpe?g)$") or n:match("%.(png)$") or n:match("%.(gif)$") or n:match("%.(webp)$")
end

-- The label as the volume builder wrote it (and as volume_member holds it).
function LegacyVolume.label(value)
    local label = tostring(value or "Chapter"):gsub("[%z\1-\31/\\]", "_")
        :gsub("%s+", " "):gsub("^ +", ""):gsub(" +$", "")
    if label == "" then label = "Chapter" end
    return label:sub(1, 72)
end

-- The chapters of a volume, in order: { { label, first, last, pages } },
-- first/last = page numbers in the whole volume (what the reader showed).
-- pages: { name, ext, method, crc, compressed, plain, offset } per image.
-- Returns nil for a CBZ whose pages are not in "NNN - label/" folders.
function LegacyVolume.chapters(path)
    local f = assert(io.open(path, "rb"))
    local ok, result = pcall(function()
        local size = assert(f:seek("end"))
        local tail_start = math.max(0, size - 65557)
        local tail = read_at(f, tail_start, size - tail_start)
        local eocd
        for p = #tail - 21, 1, -1 do
            if tail:sub(p, p + 3) == "PK\005\006" and p + 21 + u16(tail, p + 20) == #tail then
                eocd = p; break
            end
        end
        assert(eocd, "CBZ directory is missing")
        local count = u16(tail, eocd + 10)
        local cd_size, cd_offset = u32(tail, eocd + 12), u32(tail, eocd + 16)
        assert(count < 65535 and cd_size <= LegacyVolume.MAX_DIRECTORY
            and cd_offset + cd_size <= tail_start + eocd - 1, "CBZ directory is unsupported")
        local cd = read_at(f, cd_offset, cd_size)
        local chapters, by_label, cursor, n = {}, {}, 1, 0
        for _ = 1, count do
            assert(cd:sub(cursor, cursor + 3) == "PK\001\002", "Damaged CBZ directory")
            local flags, method = u16(cd, cursor + 8), u16(cd, cursor + 10)
            local name_len, extra_len, comment_len = u16(cd, cursor + 28), u16(cd, cursor + 30), u16(cd, cursor + 32)
            local next_cursor = cursor + 46 + name_len + extra_len + comment_len
            assert(next_cursor - 1 <= #cd, "Truncated CBZ entry")
            local name = cd:sub(cursor + 46, cursor + 45 + name_len)
            local ext = is_image(name)
            if ext then
                n = n + 1
                local label = name:match("^%d+ %- ([^/]+)/[^/]+$")
                if not label then return nil end -- not a volume
                assert(flags % 2 == 0 and (method == 0 or method == 8), "Encrypted or unsupported CBZ entry")
                local chapter = by_label[label]
                if not chapter then
                    chapter = { label = label, first = n, pages = {} }
                    chapters[#chapters + 1] = chapter
                    by_label[label] = chapter
                end
                assert(chapter == chapters[#chapters], "Chapter pages are not together in the volume")
                chapter.last = n
                local compressed, plain = u32(cd, cursor + 20), u32(cd, cursor + 24)
                local local_offset = u32(cd, cursor + 42)
                local header = read_at(f, local_offset, 30)
                assert(header:sub(1, 4) == "PK\003\004", "Damaged CBZ entry")
                local data_offset = local_offset + 30 + u16(header, 27) + u16(header, 29)
                assert(data_offset + compressed <= cd_offset, "CBZ entry runs past the directory")
                chapter.pages[#chapter.pages + 1] = { name = name, ext = ext, method = method,
                    crc = u32(cd, cursor + 16), compressed = compressed, plain = plain, offset = data_offset }
            end
            cursor = next_cursor
        end
        return #chapters > 0 and chapters or nil
    end)
    f:close()
    if not ok then error(result, 0) end
    return result
end

function LegacyVolume.find(chapters, member)
    local label = LegacyVolume.label(member)
    for _, c in ipairs(chapters or {}) do
        if c.label == label then return c end
    end
end

-- Where a chapter taken out of `volume` goes: next to it, named after the
-- chapter ("Egg 2.cbz"), never over another file.
function LegacyVolume.target(volume, member)
    local folder = volume:match("^(.*)/[^/]+$") or "."
    local name = LegacyVolume.label(member):gsub("[<>:\"|%?%*]", "_"):gsub("^[%. ]+", ""):gsub("[%. ]+$", "")
    if name == "" then name = "Chapter" end
    for n = 1, 1000 do
        local candidate = folder .. "/" .. name .. (n == 1 and "" or " (" .. n .. ")") .. ".cbz"
        if candidate ~= volume and not lfs.attributes(candidate) then
            os.remove(candidate .. ".part") -- left by an earlier try that was cut short
            return candidate
        end
    end
    error("Too many files named " .. name, 0)
end

-- Copy one chapter of a volume into its own CBZ at `target` (written as
-- target.part, checked, then renamed). Returns the chapter's
-- { label, first, last, pages } (first/last in the volume).
function LegacyVolume.extract(volume, member, target)
    local chapters = assert(LegacyVolume.chapters(volume), "Not a volume CBZ")
    local chapter = assert(LegacyVolume.find(chapters, member), "Chapter not found in volume: " .. tostring(member))
    local part = target .. ".part"
    local input = assert(io.open(volume, "rb"))
    local output, err = io.open(part, "wb")
    if not output then input:close(); error(err, 0) end
    local ok, problem = pcall(function()
        local position, central = 0, {}
        local function write(data)
            assert(output:write(data), "Cannot write the chapter (is the storage full?)")
            position = position + #data
            assert(position < LegacyVolume.MAX_BYTES, "Chapter is too large")
        end
        for i, page in ipairs(chapter.pages) do
            local name = string.format("%04d.%s", i, page.ext)
            local common = le(0, 2) .. le(page.method, 2) .. le(0, 2) .. le(33, 2)
                .. le(page.crc, 4) .. le(page.compressed, 4) .. le(page.plain, 4) .. le(#name, 2)
            local offset = position
            write("PK\003\004" .. le(20, 2) .. common .. le(0, 2) .. name)
            assert(input:seek("set", page.offset))
            local left = page.compressed
            while left > 0 do
                local data = input:read(math.min(left, 65536))
                assert(data and #data > 0, "Volume ended early")
                write(data)
                left = left - #data
            end
            central[#central + 1] = "PK\001\002" .. le(20, 2) .. le(20, 2) .. common
                .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 4) .. le(offset, 4) .. name
        end
        local cd_offset = position
        for _, header in ipairs(central) do write(header) end
        write("PK\005\006" .. le(0, 2) .. le(0, 2) .. le(#central, 2) .. le(#central, 2)
            .. le(position - cd_offset, 4) .. le(cd_offset, 4) .. le(0, 2))
        assert(output:flush(), "Cannot write the chapter (is the storage full?)")
    end)
    input:close()
    local closed, close_err = output:close()
    if ok and not closed then ok, problem = false, close_err end
    if ok then
        -- The new file lists the same pages, with the same checksums and sizes.
        ok, problem = pcall(function()
            local f = assert(io.open(part, "rb"))
            local size = f:seek("end")
            f:close()
            local expect = 0
            for i, page in ipairs(chapter.pages) do
                expect = expect + 2 * (46 + #string.format("%04d.%s", i, page.ext)) - 16 + page.compressed
            end
            assert(size == expect + 22, "Written chapter has the wrong size")
        end)
    end
    if not ok then
        os.remove(part)
        error(problem, 0)
    end
    assert(os.rename(part, target), "Cannot rename the chapter file")
    return chapter
end

return LegacyVolume
