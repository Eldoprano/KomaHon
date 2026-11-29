local repo = os.getenv("MANGA_REPO") or "."
local LibraryFile = dofile(repo .. "/plugins/mangalibrary.koplugin/libraryfile.lua")
local lfs = require("libs/libkoreader-lfs")
local root = os.tmpname()
os.remove(root)
assert(lfs.mkdir(root))
local count = 0
local function check(value, message)
    assert(value, message)
    count = count + 1
end

local manga = { id = "series:1", title = "A Manga: Title?" }
local first = { id = "chapter:a", title = "Chapter 1 - A long title", number = 1 }
local path, folder = LibraryFile.plan(root, "weebcentral", manga, first)
check(path == folder .. "/Chapter 001.cbz", "Chapter number is a clean, sortable filename")
check(folder == root .. "/A Manga_ Title_", "Manga title is legible and safe")
check(LibraryFile.plan(root, "weebcentral", { id = manga.id, title = "Renamed" }, first) == path,
    "Existing path remains stable after a source title change")
local second = { id = "chapter:b", title = "Chapter 1 - Other scanlation", number = 1 }
local duplicate = LibraryFile.plan(root, "weebcentral", manga, second)
check(duplicate == folder .. "/Chapter 001 (2).cbz", "Same-number chapters never overwrite")
local decimal = LibraryFile.plan(root, "weebcentral", manga,
    { id = "chapter:c", title = "Chapter 1.5", number = 1.5 })
check(decimal == folder .. "/Chapter 001.5.cbz", "Fractional chapters retain their number")
local another, second_folder = LibraryFile.plan(root, "mangadex", manga, first)
check(another ~= path and second_folder ~= folder, "Different source editions stay distinct")
check(second_folder:find("mangadex", 1, true), "Only collided title needs source disambiguation")
local unsafe = LibraryFile.plan(root, "weebcentral", manga,
    { id = "../escape", title = "../odd/name", number = nil })
check(not unsafe:find("/%.%./") and unsafe:find("odd_name", 1, true), "Chapter title cannot escape folder")
local blocked = folder .. "/Chapter 002.cbz"
local file = assert(io.open(blocked, "wb"))
assert(file:write("existing unknown archive"))
assert(file:close())
local reserved = LibraryFile.plan(root, "weebcentral", manga,
    { id = "chapter:d", title = "Chapter 2", number = 2 })
check(reserved ~= blocked, "Unknown existing archive is never overwritten")

print("libraryfile: " .. count .. " checks passed")
