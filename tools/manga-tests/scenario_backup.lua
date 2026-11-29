-- Backup create → wipe → restore via the UI screen (synchronous jobs).
local app = PLUGIN.app
app.settings:saveSetting("download_dir", "/tmp/mangalibrary-shot/Manga")
os.execute("mkdir -p /tmp/mangalibrary-shot/Manga")
local e = app:entry("mangadex", { id = "8f3e1818-a015-491d-bd81-3addc4d7d56a", title = "Backup Test",
    url = "https://mangadex.org/title/8f3e1818-a015-491d-bd81-3addc4d7d56a", author = "A" })
e.chapters = { { id = "11111111-1111-1111-1111-111111111111", title = "Chapter 1", number = 1, url = "https://mangadex.org/chapter/11111111-1111-1111-1111-111111111111" },
    { id = "22222222-2222-2222-2222-222222222222", title = "Chapter 2", number = 2, url = "https://mangadex.org/chapter/22222222-2222-2222-2222-222222222222" } }
app:setFavorite(e, true)
app.categories[1] = "Reading"; e.categories = { "Reading" }
app:markRead(e, { "11111111-1111-1111-1111-111111111111" }, true)
local s = app:open("backup", { mode = "create" })
s:onShown()
print(table.concat(s.log, "\n"))
local lfs = require("libs/libkoreader-lfs")
local file
for f in lfs.dir("/tmp/mangalibrary-shot/Manga/backups") do if f:match("%.tachibk$") then file = "/tmp/mangalibrary-shot/Manga/backups/" .. f end end
assert(file, "backup written")
shot("backup_01_created")
for k in pairs(app.library) do app.library[k] = nil end
for i = #app.categories, 1, -1 do app.categories[i] = nil end
app:pop()
local r = app:open("backup", { mode = "restore" })
shot("backup_02_pick")
r:restore(file)
print(table.concat(r.log, "\n"))
local key = "mangadex:8f3e1818-a015-491d-bd81-3addc4d7d56a"
local back = app.library[key]
assert(back and back.favorite, "entry restored: " .. tostring(next(app.library)))
assert(back.read["11111111-1111-1111-1111-111111111111"] and not back.read["22222222-2222-2222-2222-222222222222"], "read state restored")
assert(app.categories[1] == "Reading" and back.categories[1] == "Reading", "category restored")
shot("backup_03_restored")
print("Backup UI round trip passed")
