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

-- A long title without ASCII keeps its text (cut at a whole character).
do
    local kanji = string.rep("漫画", 30) -- 180 bytes
    local _, jfolder = LibraryFile.plan(root, "mangadex", { id = "jp:1", title = kanji },
        { id = "jp:c1", title = "第1話", number = 1 })
    local name = jfolder:match("([^/]+)$")
    check(name == string.rep("漫画", 16), "a long Japanese title is cut at a character, not replaced: " .. name)
    local mixed = string.rep("a", 95) .. "é" -- the cut falls inside the last character
    local _, mfolder = LibraryFile.plan(root, "mangadex", { id = "jp:2", title = mixed },
        { id = "jp:c1", number = 1 })
    check(mfolder:match("([^/]+)$") == string.rep("a", 95), "a character cut in half is dropped")
    local jpath = LibraryFile.plan(root, "mangadex", { id = "jp:1", title = kanji },
        { id = "jp:c2", title = string.rep("話", 40) })
    check(jpath:match("([^/]+)%.cbz$") == string.rep("話", 26), "same for a long chapter title")
end

-- Empty marker files (a power cut on FAT leaves them) do not stop downloads.
do
    local m = { id = "empty:1", title = "Empty markers" }
    local p1, f1 = LibraryFile.plan(root, "mangadex", m, { id = "e:c1", number = 1 })
    local function truncate(path) local f = assert(io.open(path, "wb")); f:close() end
    truncate(f1 .. "/.mangalibrary-index")
    local ok, p2 = pcall(LibraryFile.plan, root, "mangadex", m, { id = "e:c2", number = 2 })
    check(ok and p2 == f1 .. "/Chapter 002.cbz", "an empty chapter index is started again: " .. tostring(p2))
    truncate(f1 .. "/.mangalibrary-id")
    local ok2, p3, f3 = pcall(LibraryFile.plan, root, "mangadex", m, { id = "e:c3", number = 3 })
    check(ok2 and f3 ~= f1 and p3 == f3 .. "/Chapter 003.cbz", "an empty id file does not break planning: " .. tostring(p3))
    local ok3 = pcall(LibraryFile.plan, root, "mangadex", { id = "other:1", title = "Another manga" }, { id = "o:c1", number = 1 })
    check(ok3, "nor downloads of other manga")
    check(p1 == f1 .. "/Chapter 001.cbz", "(first path as planned)")
end

print("libraryfile: " .. count .. " checks passed")
