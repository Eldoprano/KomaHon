-- Stable, human-readable Nickel library paths. Never rename a published CBZ.
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end
local module_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])") or "./"
local Zip = dofile(module_dir .. "zip.lua")
local LibraryFile = {}

local function hex(value)
    return (tostring(value):gsub(".", function(c) return string.format("%02x", c:byte()) end))
end
local function unhex(value)
    if type(value) ~= "string" or #value % 2 ~= 0 or value:find("[^%x]") then return nil end
    return (value:gsub("..", function(pair) return string.char(tonumber(pair, 16)) end))
end
local function digest(value)
    return string.format("%08x", Zip.crc32(value))
end
local function component(value, limit)
    local name = tostring(value or ""):gsub("[%z\1-\31<>:\"/\\|%?%*]", "_")
    name = name:gsub("%s+", " "):gsub("^ +", ""):gsub(" +$", "")
    name = name:gsub("^[%. ]+", ""):gsub("[%. ]+$", "")
    if #name > limit then
        name = name:sub(1, limit)
        -- Do not leave an incomplete UTF-8 sequence at the end.
        while #name > 0 and name:byte(-1) >= 128 do
            name = name:sub(1, -2)
        end
        name = name:gsub("[%. ]+$", "")
    end
    if name == "" or name == "." or name == ".." then name = "Untitled" end
    return name
end
local function mkdirs(path)
    assert(type(path) == "string" and path:sub(1, 1) == "/" and path ~= "/", "Absolute library folder required")
    local current = "/"
    for part in path:gmatch("[^/]+") do
        assert(part ~= "." and part ~= ".." and not part:find("%z"), "Unsafe library folder")
        current = current .. (current == "/" and "" or "/") .. part
        local attr = lfs.symlinkattributes(current)
        if attr then
            assert(attr.mode == "directory", "Library path is not a directory: " .. current)
        else
            local ok, err = lfs.mkdir(current)
            assert(ok, "Cannot create library folder: " .. tostring(err))
        end
    end
end
local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local value = f:read(4 * 1024 * 1024 + 1)
    f:close()
    assert(#value <= 4 * 1024 * 1024, "Manga path index is too large")
    return value
end
local function atomic(path, value)
    local part = path .. ".part"
    local f = assert(io.open(part, "wb"))
    assert(f:write(value))
    assert(f:close())
    assert(os.rename(part, path))
end
local function chapter_label(chapter)
    local number = chapter.number
    if type(number) == "number" and number >= 0 and number < 1000000 and number == number then
        local whole = math.floor(number)
        if number == whole then return string.format("Chapter %03d", whole) end
        local suffix = tostring(number):match("%.(%d+)")
        if suffix then return string.format("Chapter %03d.%s", whole, suffix) end
    end
    return component(chapter.title or "Oneshot", 80)
end

-- Reserve a stable path for a chapter. A hidden map disambiguates scanlations
-- with the same number without cluttering visible filenames with source IDs.
function LibraryFile.plan(root, source_id, manga, chapter)
    assert(type(manga) == "table" and manga.id and type(chapter) == "table" and chapter.id)
    assert(type(source_id) == "string" and source_id ~= "")
    root = tostring(root or "/mnt/onboard/Manga"):gsub("/+$", "")
    mkdirs(root)
    local identity = hex(source_id .. "\n" .. tostring(manga.id))
    local folder
    -- Retain the old visible title if a source subsequently renames the manga.
    for name in lfs.dir(root) do
        if name ~= "." and name ~= ".." then
            local candidate = root .. "/" .. name
            if lfs.symlinkattributes(candidate, "mode") == "directory"
                and read(candidate .. "/.mangalibrary-id") == identity .. "\n" then
                folder = candidate
                break
            end
        end
    end
    if not folder then
        local title = component(manga.title, 96)
        for n = 1, 1000 do
            local suffix = n == 1 and "" or (n == 2 and " (" .. component(source_id, 24) .. ")"
                or " (" .. component(source_id, 24) .. " " .. digest(identity .. n) .. ")")
            local candidate = root .. "/" .. title .. suffix
            local attr = lfs.symlinkattributes(candidate)
            if not attr then
                assert(lfs.mkdir(candidate))
                atomic(candidate .. "/.mangalibrary-id", identity .. "\n")
                folder = candidate
                break
            elseif attr.mode == "directory" and read(candidate .. "/.mangalibrary-id") == identity .. "\n" then
                folder = candidate
                break
            end
        end
        assert(folder, "Too many manga with the same title")
    end
    local index_path = folder .. "/.mangalibrary-index"
    local index = read(index_path) or "MANGA_LIBRARY_V1\n"
    assert(index:sub(1, 17) == "MANGA_LIBRARY_V1\n", "Unsupported manga path index")
    local chapter_id = hex(tostring(chapter.id))
    local used = {}
    for id, encoded_name in index:gmatch("([^\t\n]+)\t([^\t\n]+)\n") do
        local name = unhex(encoded_name)
        assert(name and name ~= "" and not name:find("[/\\%z]"), "Damaged manga path index")
        used[name:lower()] = true
        if id == chapter_id then return folder .. "/" .. name, folder end
    end
    local label = chapter_label(chapter)
    local name
    for n = 1, 1000 do
        local candidate = label .. (n == 1 and "" or " (" .. n .. ")") .. ".cbz"
        if not used[candidate:lower()] and not lfs.symlinkattributes(folder .. "/" .. candidate) then
            name = candidate
            break
        end
    end
    assert(name, "Too many chapters with the same title")
    atomic(index_path, index .. chapter_id .. "\t" .. hex(name) .. "\n")
    return folder .. "/" .. name, folder
end

-- Nickel records reading progress against the CBZ's full path. This is a
-- read-only hint, never proof of having finished a different edition.
function LibraryFile.nickelStatus(path, db_path)
    assert(type(path) == "string" and path:sub(1, 1) == "/")
    db_path = db_path or "/mnt/onboard/.kobo/KoboReader.sqlite"
    if not lfs.attributes(db_path, "mode") then return nil, "Nickel database unavailable" end
    local ok, result = pcall(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(db_path, "ro")
        local query_ok, row = pcall(function()
            local stmt = conn:prepare([[SELECT ReadStatus, ___PercentRead, DateLastRead
                FROM content WHERE ContentID = ? AND MimeType = 'application/x-cbz' LIMIT 1]])
            local value = stmt:bind("file://" .. path):step()
            stmt:close()
            return value
        end)
        conn:close()
        if not query_ok then error(row) end
        if not row then return { indexed = false } end
        return { indexed = true, read_status = tonumber(row[1]) or 0,
            percent_read = tonumber(row[2]) or 0, date_last_read = row[3] }
    end)
    if not ok then return nil, tostring(result) end
    return result
end

return LibraryFile
