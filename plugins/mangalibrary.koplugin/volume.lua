-- Immutable, bounded CBZ volume builder. Existing Nickel books are never rewritten.
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end
local here = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])") or "./"
local Zip = dofile(here .. "zip.lua")
local LibraryFile = dofile(here .. "libraryfile.lua")
local Volume = { MAX_CHAPTERS = 20, MAX_PAGES = 2000, MAX_BYTES = 2 * 1024 * 1024 * 1024,
    MAX_SECONDS = 30 * 60 }

local function u16(s, p)
    local a, b = s:byte(p, p + 1)
    assert(b, "Truncated ZIP field")
    return a + b * 256
end
local function u32(s, p)
    local a, b, c, d = s:byte(p, p + 3)
    assert(d, "Truncated ZIP field")
    return a + b * 256 + c * 65536 + d * 16777216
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
local function close_files(files)
    for _, item in ipairs(files) do if item.file then item.file:close(); item.file = nil end end
end
local function parse(path)
    local f = assert(io.open(path, "rb"))
    local ok, result = pcall(function()
        local size = assert(f:seek("end"))
        assert(size > 22 and size <= Volume.MAX_BYTES, "Chapter CBZ size is unsupported")
        local tail_start = math.max(0, size - 65557)
        local tail = read_at(f, tail_start, size - tail_start)
        local eocd
        for p = #tail - 21, 1, -1 do
            if tail:sub(p, p + 3) == "PK\005\006" and p + 21 + u16(tail, p + 20) == #tail then
                eocd = p; break
            end
        end
        assert(eocd, "Missing ZIP directory (ZIP64 and split ZIPs unsupported)")
        assert(u16(tail, eocd + 4) == 0 and u16(tail, eocd + 6) == 0,
            "Split ZIPs are unsupported")
        local count = u16(tail, eocd + 10)
        assert(count == u16(tail, eocd + 8) and count < 65535,
            "ZIP64 or damaged ZIP directory")
        local cd_size, cd_offset = u32(tail, eocd + 12), u32(tail, eocd + 16)
        assert(cd_offset + cd_size <= tail_start + eocd - 1 and cd_size <= 4 * 1024 * 1024,
            "Oversized or damaged ZIP directory")
        local cd = read_at(f, cd_offset, cd_size)
        local entries, cursor = {}, 1
        for _ = 1, count do
            assert(cd:sub(cursor, cursor + 3) == "PK\001\002", "Damaged ZIP entry")
            local flags, method = u16(cd, cursor + 8), u16(cd, cursor + 10)
            assert(flags % 2 == 0 and (method == 0 or method == 8),
                "Encrypted or unsupported ZIP entry")
            local compressed, plain = u32(cd, cursor + 20), u32(cd, cursor + 24)
            assert(compressed < 4294967295 and plain < 4294967295,
                "ZIP64 entry unsupported")
            local name_len, extra_len, comment_len = u16(cd, cursor + 28),
                u16(cd, cursor + 30), u16(cd, cursor + 32)
            local next_cursor = cursor + 46 + name_len + extra_len + comment_len
            assert(next_cursor - 1 <= #cd, "Truncated ZIP entry")
            local name = cd:sub(cursor + 46, cursor + 45 + name_len)
            local local_offset = u32(cd, cursor + 42)
            assert(local_offset < cd_offset, "Invalid ZIP local offset")
            local local_header = read_at(f, local_offset, 30)
            assert(local_header:sub(1, 4) == "PK\003\004", "Damaged local ZIP entry")
            assert(u16(local_header, 7) == flags and u16(local_header, 9) == method,
                "Inconsistent ZIP entry")
            local local_name = read_at(f, local_offset + 30, u16(local_header, 27))
            assert(local_name == name, "Inconsistent ZIP filename")
            local data_offset = local_offset + 30 + u16(local_header, 27) + u16(local_header, 29)
            assert(data_offset + compressed <= cd_offset, "ZIP entry runs past directory")
            -- CBZ images only; skip directory entries and metadata while retaining page order.
            local ext = name:lower():match("%.(jpe?g)$") or name:lower():match("%.(png)$")
                or name:lower():match("%.(gif)$") or name:lower():match("%.(webp)$")
            if ext and not name:find("%z") then
                entries[#entries + 1] = { method = method, crc = u32(cd, cursor + 16),
                    compressed = compressed, plain = plain, data_offset = data_offset, ext = ext,
                    original_name = name }
            end
            cursor = next_cursor
        end
        assert(cursor == #cd + 1, "Damaged ZIP directory size")
        assert(#entries > 0, "Chapter CBZ contains no supported images")
        return { file = f, path = path, size = size, entries = entries }
    end)
    if not ok then f:close(); error(result, 0) end
    return result
end

local function safe_label(value)
    local label = tostring(value or "Chapter"):gsub("[%z\1-\31/\\]", "_")
        :gsub("%s+", " "):gsub("^ +", ""):gsub(" +$", "")
    if label == "" then label = "Chapter" end
    return label:sub(1, 72)
end
local function basename(path) return path:match("([^/]+)$") end
local function read_index(path)
    local f = io.open(path, "rb")
    if not f then return "MANGA_LIBRARY_V1\n" end
    local value = f:read(1024 * 1024 + 1)
    f:close()
    assert(#value <= 1024 * 1024 and value:sub(1, 17) == "MANGA_LIBRARY_V1\n",
        "Damaged volume index")
    return value
end
local function write_index(path, value)
    local part = path .. ".part"
    local f = assert(io.open(part, "wb"))
    assert(f:write(value)); assert(f:close()); assert(os.rename(part, path))
end
local function signature(chapters)
    local fields = {}
    for _, chapter in ipairs(chapters) do
        fields[#fields + 1] = chapter.path .. "\n" .. chapter.size .. "\n"
        for _, page in ipairs(chapter.entries) do
            fields[#fields + 1] = page.original_name .. "\n" .. page.crc .. ":"
                .. page.compressed .. ":" .. page.plain .. "\n"
        end
    end
    local value = table.concat(fields)
    return string.format("%08x%08x%08x", Zip.crc32(value),
        Zip.crc32(value:reverse()), #value)
end
local function emit(chapters, output_path, progress, guard)
    local output = assert(io.open(output_path, "wb"))
    local ok, err = pcall(function()
        local central, position, done, total = {}, 0, 0, 0
        for _, chapter in ipairs(chapters) do total = total + #chapter.entries end
        local function write(value)
            assert(output:write(value), "Cannot write volume")
            position = position + #value
            assert(position < Volume.MAX_BYTES, "Volume reached the 2 GiB limit")
        end
        for chapter_i, chapter in ipairs(chapters) do
            local label = string.format("%03d - %s", chapter_i, safe_label(chapter.label))
            for page_i, page in ipairs(chapter.entries) do
                guard()
                local name = string.format("%s/%04d.%s", label, page_i, page.ext)
                local common = le(0, 2) .. le(page.method, 2) .. le(0, 2) .. le(33, 2)
                    .. le(page.crc, 4) .. le(page.compressed, 4) .. le(page.plain, 4)
                    .. le(#name, 2)
                local offset = position
                write("PK\003\004" .. le(20, 2) .. common .. le(0, 2) .. name)
                assert(chapter.file:seek("set", page.data_offset))
                local left = page.compressed
                while left > 0 do
                    guard()
                    local data = chapter.file:read(math.min(left, 65536))
                    assert(data and #data > 0, "Chapter changed while grouping")
                    write(data)
                    left = left - #data
                end
                central[#central + 1] = "PK\001\002" .. le(20, 2) .. le(20, 2)
                    .. common .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 2)
                    .. le(0, 4) .. le(offset, 4) .. name
                done = done + 1
                if done == 1 or done == total or done % 50 == 0 then -- keep crash.log short
                    io.stdout:write(string.format("[mangalibrary volume %d/%d] %s\n", done, total, name))
                    io.stdout:flush()
                end
                if progress and progress(done, total, name) == false then error("Volume cancelled") end
                assert(output:flush(), "Cannot checkpoint volume")
            end
        end
        local cd_offset = position
        for _, header in ipairs(central) do write(header) end
        local cd_size = position - cd_offset
        write("PK\005\006" .. le(0, 2) .. le(0, 2) .. le(#central, 2)
            .. le(#central, 2) .. le(cd_size, 4) .. le(cd_offset, 4) .. le(0, 2))
        assert(output:flush())
    end)
    local closed, close_err = output:close()
    if not ok then error(err, 0) end
    assert(closed, close_err)
end

-- chapters: ordered {path = absolute CBZ path, label = optional display name}.
-- opts.prune_unindexed removes only source files absent from the live Nickel DB;
-- a failed/unknown database lookup or existing Nickel record always keeps them.
-- opts.prune_all explicitly removes every source after successful validation;
-- callers must first handle any Nickel reading progress and update their library map.
function Volume.build(chapters, opts)
    opts = opts or {}
    assert(type(chapters) == "table" and #chapters >= 1
        and #chapters <= Volume.MAX_CHAPTERS, "Select 1 to 20 downloaded chapters")
    local started = os.time()
    local function guard()
        assert(os.time() - started < Volume.MAX_SECONDS,
            "Volume reached its 30-minute limit; chapter CBZs remain intact")
    end
    local parsed, folder, total_pages, total_bytes = {}, nil, 0, 0
    local ok, result = pcall(function()
        local seen = {}
        for i, item in ipairs(chapters) do
            guard()
            local path = type(item) == "table" and item.path or item
            assert(type(path) == "string" and path:sub(1, 1) == "/"
                and path:lower():sub(-4) == ".cbz" and not path:find("%z"),
                "Absolute chapter CBZ path required")
            local parent = path:match("^(.*)/[^/]+$")
            assert(parent and parent ~= "" and (not folder or folder == parent),
                "All chapters must share one manga folder")
            folder = parent
            assert(not seen[path], "Duplicate chapter selected")
            seen[path] = true
            local attr = lfs.symlinkattributes(path)
            assert(attr and attr.mode == "file", "Chapter CBZ is missing or not a regular file")
            local chapter = parse(path)
            chapter.label = type(item) == "table" and item.label or basename(path):sub(1, -5)
            chapter.size = attr.size
            parsed[#parsed + 1] = chapter
            total_pages = total_pages + #chapter.entries
            total_bytes = total_bytes + chapter.size
            assert(total_pages <= Volume.MAX_PAGES and total_bytes <= Volume.MAX_BYTES,
                "Volume exceeds 2000 pages or 2 GiB; retry with fewer chapters")
            io.stdout:write(string.format("[mangalibrary volume %d/%d] checked %s (%d pages)\n",
                i, #chapters, basename(path), #chapter.entries))
            io.stdout:flush()
        end
        local sig = signature(parsed)
        local index_path = folder .. "/.mangalibrary-volume-index"
        local index = read_index(index_path)
        local filename
        for indexed_sig, indexed_name in index:gmatch("([^\t\n]+)\t([^\t\n]+)\n") do
            if indexed_sig == sig then filename = indexed_name; break end
        end
        if not filename then
            local first, last = safe_label(parsed[1].label), safe_label(parsed[#parsed].label)
            local first_number, last_number = first:match("^Chapter (%d+)$"),
                last:match("^Chapter (%d+)$")
            local suffix = first == last and first or (first_number and last_number
                and ("Chapters " .. first_number .. "-" .. last_number)
                or (first .. "-" .. last))
            suffix = suffix:sub(1, 120)
            local next_number = 1
            for name in lfs.dir(folder) do
                local number = tonumber(name:match("^Volume (%d+) %-") or "")
                if number and number >= next_number then next_number = number + 1 end
            end
            for i = next_number, 999 do
                local candidate = string.format("Volume %02d - %s.cbz", i, suffix)
                if not lfs.symlinkattributes(folder .. "/" .. candidate) then
                    filename = candidate; break
                end
            end
            assert(filename, "Too many volumes in this folder")
            write_index(index_path, index .. sig .. "\t" .. filename .. "\n")
        end
        assert(filename ~= "" and not filename:find("[/\\%z]"), "Damaged volume index")
        local target = folder .. "/" .. filename
        local existing = lfs.symlinkattributes(target)
        if existing then
            assert(existing.mode == "file", "Volume path is occupied")
        else
            local part = target .. ".part"
            local wrote, write_err = pcall(emit, parsed, part, opts.progress, guard)
            if not wrote then error(write_err, 0) end
            guard()
            assert(os.rename(part, target), "Cannot publish volume")
        end
        -- Structural validation precedes every optional source deletion.
        local verified = parse(target)
        local matches, verify_error = pcall(function()
            assert(#verified.entries == total_pages, "Published volume has missing pages")
            local n = 0
            for _, chapter in ipairs(parsed) do
                for _, page in ipairs(chapter.entries) do
                    n = n + 1
                    local found = verified.entries[n]
                    assert(found.method == page.method and found.crc == page.crc
                        and found.compressed == page.compressed and found.plain == page.plain,
                        "Published volume page differs from source")
                end
            end
        end)
        verified.file:close()
        if not matches then error(verify_error, 0) end
        local removed, kept = {}, {}
        for _, chapter in ipairs(parsed) do
            if opts.prune_all then
                if os.remove(chapter.path) then
                    removed[#removed + 1] = chapter.path
                else
                    kept[#kept + 1] = chapter.path
                end
            elseif opts.prune_unindexed then
                local status = LibraryFile.nickelStatus(chapter.path, opts.db_path)
                if status and status.indexed == false then
                    if os.remove(chapter.path) then
                        removed[#removed + 1] = chapter.path
                    else
                        kept[#kept + 1] = chapter.path
                    end
                else
                    kept[#kept + 1] = chapter.path
                end
            else
                kept[#kept + 1] = chapter.path
            end
        end
        return { path = target, removed = removed, kept = kept, pages = total_pages,
            already_exists = existing ~= nil }
    end)
    close_files(parsed)
    if not ok then error(result, 0) end
    return result
end

return Volume
