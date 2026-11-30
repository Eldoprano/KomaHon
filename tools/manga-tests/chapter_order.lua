-- Chapter numbers and "Next N chapters" (suwayomi.lua chapterNumber,
-- app.lua sortChapters, ui/manga.lua unreadChapters): a chapter name with two
-- numbers keeps the right one, and the next chapters to download follow the
-- reading order, also with specials, missing numbers and hidden groups.
-- Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "chapter-order")
local app, check = H.app, H.check
local Suwayomi = dofile(root .. "/plugins/mangalibrary.koplugin/suwayomi.lua")

local N = Suwayomi.chapterNumber
check(N("Ch. 31.5 - Special Chapter 2", 31.5) == 31.5, "the server's number stays when the name says it")
check(N("Group 2 Chapter 386", 2) == 386, "a misread group number gives way to 'Chapter N'")
check(N("Special Chapter 2 (Ch. 31.5)", 7) == 2, "no marker agrees with the server: the first one")
check(N("Ch. 9.5 - Special Chapter", 9.5) == 9.5, "decimal")
check(N("Vol. 3 Ch. 12", 3) == 12, "'Ch. N' beats the volume")
check(N("Epilogue", -1) == nil and N("Epilogue", nil) == nil, "no number")
check(N("Episode 7", 7) == 7 and N(nil, 4) == 4, "nothing explicit: the server's number")
check(N("Chapter 5: Chapter 1 again", 5) == 5, "two markers, server agrees with one")

-- The list of the manga this was found on: specials between whole numbers.
local chapters, order = {}, 0
local function add(title, server_number)
    order = order + 1
    chapters[#chapters + 1] = { id = "c" .. order, title = title, number = N(title, server_number),
        source_order = order, date_upload = 1700000000 + (title:find("Special") and 90000000 or order) }
end
add("Ch. 1", 1); add("Ch. 2", 2); add("Ch. 3", 3); add("Ch. 4", 4); add("Ch. 5", 5)
add("Ch. 31", 31); add("Ch. 31.5 - Special Chapter 2", 31.5); add("Ch. 32", 32)
-- Stored newest first, as sources list them.
local stored = {}
for i = #chapters, 1, -1 do stored[#stored + 1] = chapters[i] end

local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
Fake.install(app, "stub")
local entry = { source = "stub", favorite = true, manga = { id = "fox", title = "Fox" }, chapters = stored,
    read = {}, fetched = {}, downloads = {} }
app.library["stub:fox"] = entry
local queued
app.downloadChapters = function(_, _, list) queued = list end
app:open("manga", { entry = entry })
local screen = app:top()
local function titles(list)
    local out = {}
    for _, c in ipairs(list) do out[#out + 1] = c.title end
    return table.concat(out, "|")
end
check(titles(screen:unreadChapters(5)) == "Ch. 1|Ch. 2|Ch. 3|Ch. 4|Ch. 5", "next 5: " .. titles(screen:unreadChapters(5)))
entry.read = { c1 = true, c2 = true, c3 = true, c4 = true }
check(titles(screen:unreadChapters(3)) == "Ch. 5|Ch. 31|Ch. 31.5 - Special Chapter 2", "the special after its chapter")

-- The same number twice: the source's order decides, whatever the dates say.
local twins = {
    { id = "b", title = "Ch. 2 (redo)", number = 2, source_order = 3, date_upload = 10 },
    { id = "a", title = "Ch. 2", number = 2, source_order = 2, date_upload = 99 },
    { id = "z", title = "Ch. 1", number = 1, source_order = 1, date_upload = 50 },
}
check(titles(app.sortChapters(twins, false)) == "Ch. 1|Ch. 2|Ch. 2 (redo)", "equal numbers in source order")

-- Odd numbers: no number at all goes last and keeps the list's order
-- (newest first in the list, so oldest first when reading).
entry.read = {}
entry.chapters = {
    { id = "e", title = "Epilogue" }, { id = "x2", title = "Extra 2" }, { id = "n2", title = "Ch. 2", number = 2 },
    { id = "x1", title = "Extra 1" }, { id = "n1", title = "Ch. 1", number = 1 }, { id = "p", title = "Prologue", number = 0 },
}
check(titles(screen:unreadChapters(10)) == "Prologue|Ch. 1|Ch. 2|Extra 1|Extra 2|Epilogue",
    "odd numbers: " .. titles(screen:unreadChapters(10)))

-- A hidden group's chapters are not "next".
entry.chapters = {
    { id = "g2", title = "Ch. 2", number = 2, scanlator = "Hidden" }, { id = "k2", title = "Ch. 2 ok", number = 2, scanlator = "Shown" },
    { id = "g1", title = "Ch. 1", number = 1, scanlator = "Hidden" }, { id = "k1", title = "Ch. 1 ok", number = 1, scanlator = "Shown" },
}
entry.mihon = { excluded_scanlators = { "Hidden" } }
check(titles(screen:unreadChapters(5)) == "Ch. 1 ok|Ch. 2 ok", "hidden groups left out")

print("chapter_order: " .. H.count .. " checks passed")
