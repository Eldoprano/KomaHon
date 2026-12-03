-- Migrate to a new source (ui/migrate.lua, ui/migrate_sources.lua): the
-- sources to search are chosen first (same language by default, remembered),
-- and after the migration the new manga opens with Back going to where the
-- user came from, not to the old manga. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "migrate-flow")
local app, check = H.app, H.check
app.message = function() end
app.toast = function() end
local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
Fake.install(app, "old", "en-a", "en-b", "de-a")
app.sources["de-a"].lang = "de"
for k in pairs(app.library) do app.library[k] = nil end
local old = { source = "old", favorite = true, manga = { id = "m1", title = "Some Manga" },
    chapters = { { id = "c1", number = 1 }, { id = "c2", number = 2 } }, read = { c1 = true }, fetched = {}, keep_updated = true }
app.library["old:m1"] = old

app:showTab("library")
local library = app:top()
app:open("manga", { entry = old })
app:open("migrate", { entry = old })
local picker = app:top()
check(picker.name == "mangalibrary_migrate_sources", "the sources are chosen first")
local text = H.strings(picker)
check(text:find("Stub en-a", 1, true) and text:find("Stub de-a", 1, true) and not text:find("Stub old", 1, true),
    "every other source is listed:\n" .. text)
check(text:find("Search 2", 1, true), "sources of the same language are on by default:\n" .. text)

-- A choice is remembered for the next migration.
H.tap(picker, "Stub en-b")
H.tap(picker, "Stub de-a")
H.tap(app:top(), "Search 2")
local gs = app:top()
check(gs.name == "mangalibrary_globalsearch" and #gs.order == 2 and gs.results["en-a"] and gs.results["de-a"]
    and not gs.results["en-b"], "only the chosen sources are searched")
local saved = app:pref("migrate_sources")
check(saved["en-a"] == true and saved["en-b"] == false and saved["de-a"] == true, "the choice is stored")

-- Migrating: the new manga opens, Back goes to the library.
local migrate
for _, screen in ipairs(app.stack) do if screen.name == "mangalibrary_migrate" then migrate = screen end end
migrate:run(old, app.sources["en-a"], { id = "new1", title = "Some Manga" }, true)
local new = app.library["en-a:new1"]
check(new and new.favorite and new.read.c1 and new.keep_updated == true and not old.favorite,
    "migrated, read state and Keep updated carried over")
local top = app:top()
check(top.name == "mangalibrary_manga" and top.entry == new, "the new manga's page opens, not Migrate")
app:pop()
check(app:top() == library, "Back goes to the library")

print("migrate_flow: " .. H.count .. " checks passed")
os.exit(0)
