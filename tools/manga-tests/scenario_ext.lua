-- Where sources come from: the Extensions tab, the Extension repos page and
-- the Suwayomi page on the KomaHon server (shared: nothing to add or remove)
-- and on an own server; a manga whose source no longer exists and the
-- Migrate list for those; the question about missing extensions after a restore.
local app = PLUGIN.app
app.extensions.refreshSuwayomiRepos = function(_, cb) if cb then cb(nil) end end
app:showTab("browse", { tab = 1 }); shot("ext_01_sources")
app:showTab("browse", { tab = 2 }); shot("ext_02_extensions_komahon")
app:open("options", { kind = "repos" }); shot("ext_03_repos_komahon"); app:pop()
app:open("options", { kind = "suwayomi" }); shot("ext_04_suwayomi_komahon"); app:pop()

-- Manga of removed sources, next to one that works.
local function add(source, id, title, n, read)
    local e = app:entry(source, { id = id, title = title, author = "Author", status = "ongoing",
        description = "A synthetic description, long enough to wrap over a few lines of the manga page header." }, true)
    e.chapters, e.read = {}, {}
    for c = n, 1, -1 do e.chapters[#e.chapters + 1] = { id = "c" .. c, number = c, title = "Chapter " .. c } end
    for c = 1, read do e.read["c" .. c] = true end
    app:setFavorite(e, true)
    return e
end
local gone = add("weebcentral", "W1", "A Manga From WeebCentral", 24, 9)
gone.downloads = { c10 = { path = "/tmp/mangalibrary-shot/c10.cbz", title = "Chapter 10", number = 10 } }
add("weebcentral", "W2", "Another One", 80, 80)
add("mangakakalot", "kk-1", "Kakalot Reading", 12, 3)
add("manganato", "nato-1", "Nato Reading", 5, 0)
add("mangadex", "a1b2c3d4-0000-1111-2222-333344445555", "Old MangaDex Entry", 30, 12)
add(SRC, "/manga/ok", "Still Fine", 10, 2)
app:showTab("library"); shot("ext_05_library")
app:open("manga", { entry = gone }); shot("ext_06_manga_removed_source"); app:pop()
app:showTab("browse", { tab = 3 }); shot("ext_07_browse_migrate")
app:open("migrate", { gone = true }); shot("ext_08_migrate_removed"); app:pop()
app:showTab("more"); shot("ext_09_more")

-- After a restore: the extensions the backup's manga need.
local bs = app:open("backup", { mode = "restore" })
bs.busy = true
bs.log = { "Reading /mnt/onboard/backups/app.mihon_2026-11-30.tachibk", "Added 412 manga, merged 51 existing." }
bs.ext_prompt = { install = { { name = "Asura Scans" }, { name = "Comick" }, { name = "MangaFire" }, { name = "Webtoons.com" } },
    next = function() end }
bs:refresh(); shot("ext_10_restore_extensions"); app:pop()

-- An own server: repos can be added, extensions removed.
app.settings:saveSetting("suwayomi", { url = "https://suwayomi.example.org", username = "reader", password = "x" })
app:showTab("browse", { tab = 2 }); shot("ext_11_extensions_own")
app:open("options", { kind = "repos" }); shot("ext_12_repos_own"); app:pop()
app:open("options", { kind = "suwayomi" }); shot("ext_13_suwayomi_own"); app:pop()
print("EXT OK sources=" .. #app:sourceList())
