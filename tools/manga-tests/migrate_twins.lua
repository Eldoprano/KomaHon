-- Migrate → "manga from removed sources" (app.lua goneEntries/goneTwins,
-- ui/migrate.lua): a manga the library holds twice on one removed source, as
-- "<slug>" and as Mihon's "/manga/<slug>", is listed and counted once, the row
-- says there are two copies, and migrating carries the read chapters of both
-- and takes both out of the library. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "migrate-twins")
local app, check = H.app, H.check
app.message = function() end
app.toast = function() end

local function chapters(prefix)
    local list = {}
    for n = 5, 1, -1 do list[#list + 1] = { id = prefix .. n, number = n, title = "Chapter " .. n } end
    return list
end
local function add(source, id, title, read)
    local entry = { source = source, favorite = true, manga = { id = id, title = title }, chapters = chapters(id .. "/c"),
        read = {}, fetched = {}, downloads = {}, categories = { "Reading" } }
    for _, n in ipairs(read) do entry.read[id .. "/c" .. n] = true end
    app.library[source .. ":" .. id] = entry
    return entry
end
local slug = add("mangakakalot", "running-girl", "Running Girl", { 1, 2 })
local path = add("mangakakalot", "/manga/running-girl", "Running Girl", { 1, 2, 4 })
local other = add("mangakakalot", "other-girl", "Other Girl", { 1 })
-- The same title on another removed source is another manga to migrate.
local nato = add("manganato", "running-girl", "Running Girl", {})
-- So is a manga with the same title and another id.
local same_title = add("mangakakalot", "running-girl-2", "Running Girl", {})
app:save()

check(app:goneMangaId(slug) == "running-girl" and app:goneMangaId(path) == "running-girl", "both ids name one manga")
local list, twins = app:goneEntries()
check(#list == 4 and app:goneCount() == 4, "four manga, not five: " .. #list)
local shown
for _, entry in ipairs(list) do
    check(entry ~= slug, "the copy with fewer read chapters is not listed")
    if entry == path then shown = true end
end
check(shown and twins[path] and #twins[path] == 1 and twins[path][1] == slug, "the copy with more read chapters stands for both")
check(not twins[other] and not twins[nato] and not twins[same_title], "no copies of the others")
check(#app:goneTwins(slug) == 1 and app:goneTwins(slug)[1] == path and #app:goneTwins(other) == 0, "twins from either side")

app:open("migrate", { gone = true })
local screen = app:top()
local text = H.strings(screen)
check(text:find("4 manga from sources no longer available", 1, true), "the count in the subtitle")
local rows = 0
for _ in text:gmatch("Running Girl") do rows = rows + 1 end
check(rows == 3, "three rows called Running Girl (two sources, one other id): " .. rows)
check(text:find("3 read · 5 chapters · 2 copies in library", 1, true), "the row explains the two copies")

-- Migrating from either copy moves the manga once and leaves no copy behind.
local stub = dofile(root .. "/tools/manga-tests/fakesources.lua").install(app, "stub")
function stub:chapters() return chapters("n") end
screen:run(slug, stub, { id = "new", title = "Running Girl" }, true)
local moved = app.library["stub:new"]
check(moved and moved.favorite and moved.read.n1 and moved.read.n2 and moved.read.n4 and not moved.read.n3,
    "read chapters of both copies carried over")
check(not slug.favorite and not path.favorite and other.favorite and nato.favorite, "both copies left the library")
check(app:goneCount() == 3, "three left to migrate")

print("migrate_twins: " .. H.count .. " checks passed")
os.exit(0)
