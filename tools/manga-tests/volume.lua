local repo = os.getenv("MANGA_REPO") or "."
local lfs = require("libs/libkoreader-lfs")
local Zip = dofile(repo .. "/plugins/mangalibrary.koplugin/zip.lua")
local Volume = dofile(repo .. "/plugins/mangalibrary.koplugin/volume.lua")
local root = os.tmpname()
os.remove(root)
assert(lfs.mkdir(root))
local folder = root .. "/Example manga"
assert(lfs.mkdir(folder))
local function write(path, value)
    local f = assert(io.open(path, "wb"))
    assert(f:write(value)); assert(f:close())
end
local function chapter(index, pages)
    local entries = {}
    for page = 1, pages do
        local path = root .. "/page-" .. index .. "-" .. page
        write(path, "page " .. index .. ":" .. page .. string.rep("*", 8192))
        entries[#entries + 1] = { path = path, name = string.format("%04d.jpg", page) }
    end
    local path = folder .. string.format("/Chapter %03d.cbz", index)
    Zip.write(path, entries)
    return path
end
local first, second = chapter(1, 2), chapter(2, 3)
local items = { { path = first, label = "Chapter 001" },
    { path = second, label = "Chapter 002" } }
local cancelled = pcall(Volume.build, items, { progress = function(done)
    return done ~= 1
end })
assert(not cancelled, "Cancellation must stop packaging")
assert(lfs.attributes(first) and lfs.attributes(second), "Cancellation preserves chapter CBZs")
local result = Volume.build(items)
assert(result.path:find("Volume 01 - Chapters 001-002.cbz", 1, true),
    "Volume gets a readable, stable name")
assert(result.pages == 5 and #result.removed == 0 and #result.kept == 2,
    "Grouping defaults to preserving chapter CBZs")
local retry = Volume.build(items)
assert(retry.path == result.path and retry.already_exists, "Repeated grouping never creates duplicates")
local third = chapter(3, 1)
local third_result = Volume.build({ third }, { prune_unindexed = true,
    db_path = repo .. "/dist/kobo-manga/device-backup-2026-09-26/KoboReader.sqlite" })
assert(third_result.path:find("Volume 02 - Chapter 003.cbz", 1, true),
    "Successive groups get successive volume numbers")
assert(#third_result.removed == 1 and not lfs.attributes(third),
    "Only a confirmed unindexed chapter may be pruned")
local fourth = chapter(4, 1)
local fourth_result = Volume.build({ fourth }, { prune_unindexed = true,
    db_path = folder .. "/missing.sqlite" })
assert(#fourth_result.removed == 0 and lfs.attributes(fourth),
    "Missing Nickel database conservatively retains the chapter")
local larger = {}
for i = 5, 10 do
    larger[#larger + 1] = { path = chapter(i, 1), label = string.format("Chapter %03d", i) }
end
local larger_result = Volume.build(larger)
assert(larger_result.path:find("Volume 04 - Chapters 005-010.cbz", 1, true)
    and larger_result.pages == 6, "Volumes can contain more than five chapters")
print("VOLUME_MANIFEST=" .. root)
print("volume: 8 checks passed")
