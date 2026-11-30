-- A library restored from the phone's backup, then synced with the data the
-- phone uploaded: the restored manga outside the library (only opened, no
-- chapter read) are on the server and here, so the upload must carry them
-- instead of stopping with "the upload would remove N of M manga".
-- Fixture: fixtures/sync/phone_backup.lua (synthetic). Offline, mock server.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local HERE = repo .. "/plugins/mangalibrary.koplugin/"
local Sync = dofile(HERE .. "sync.lua")
local Backup = Sync.Backup
dofile(HERE .. "removedsources.lua").register(Backup)
local phone_backup = dofile(repo .. "/tools/manga-tests/fixtures/sync/phone_backup.lua")

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. tostring(message), 2) end
    count = count + 1
end

-- The server: stores what is PUT, never anything else.
local server = { blob = nil, etag = nil, n = 0, puts = 0 }
local http = {}
function http:request(o)
    local path = o.url:match("^https?://[^/]+(/.*)$")
    local h = {}
    for k, v in pairs(o.headers or {}) do h[k:lower()] = v end
    if path == "/api/sync/event" then return { code = 204, body = "", headers = {} } end
    if path == "/api/sync/v2/capabilities" then return { code = 404, body = "", headers = {} } end
    if path == "/api/sync/content" and o.method == "GET" then
        if not server.blob then return { code = 404, body = "", headers = {} } end
        if h["if-none-match"] == server.etag then return { code = 304, body = "", headers = {} } end
        return { code = 200, body = server.blob, headers = { ETag = server.etag } }
    end
    if path == "/api/sync/content" and o.method == "PUT" then
        if h["if-match"] and h["if-match"] ~= server.etag then return { code = 412, body = "", headers = {} } end
        server.blob, server.n, server.puts = o.body, server.n + 1, server.puts + 1
        server.etag = "uuid=" .. server.n
        return { code = 200, body = "", headers = { ETag = server.etag } }
    end
    error("unexpected request " .. tostring(o.method) .. " " .. tostring(path))
end
local function on_server()
    local backup = Backup.decode(server.blob)
    local map = {}
    for _, bm in ipairs(backup.backupManga) do map[bm.source .. "|" .. bm.url] = bm end
    return map, #backup.backupManga, backup
end

local clock = 1764000000
local function tick() clock = clock + 100; return clock end

local SCANS = "suwayomi:3122156392225024195"
local function entry(source, id, title, n, extra)
    local e = { source = source, favorite = true, date_added = 1763000000,
        manga = { id = id, title = title, url = id, status = "ongoing" },
        categories = {}, chapters = {}, read = {}, bookmarks = {}, last_page = {} }
    for i = 1, n do e.chapters[i] = { id = id .. "chapter-" .. i .. "/", title = "Chapter " .. i, number = i } end
    for k, v in pairs(extra or {}) do e[k] = v end
    return e
end

-- ------------------------------------------- the Kobo's library, synced once
local library, categories, state = {}, {}, {}
for i = 1, 30 do
    local id = "/series/fav-" .. i .. "/"
    library[SCANS .. ":" .. id] = entry(SCANS, id, "Fav " .. i, 3, { read = { [id .. "chapter-1/"] = true } })
end
-- Manga kept under sources KomaHon no longer has.
library["weebcentral:01WEEB"] = entry("weebcentral", "01WEEB", "Weeb", 2,
    { manga = { id = "01WEEB", title = "Weeb", url = "https://weebcentral.com/series/01WEEB/Weeb" } })
library["mangadex:11111111-2222-3333-4444-555555555555"] = entry("mangadex",
    "11111111-2222-3333-4444-555555555555", "Dex", 1)
-- The same manga twice, under two spellings of a removed source's id: one
-- in the library, a leftover copy outside it.
local kakalot = Backup.mihonSource("mangakakalot")
for _, id in ipairs({ "twice", "/manga/twice" }) do
    library["mangakakalot:" .. id] = entry("mangakakalot", id, "Twice", 2, {
        favorite = id == "twice",
        mihon = { source_id = kakalot, source_name = "Mangakakalot", url = "/manga/twice" } })
end
local function new_client()
    return Sync.new(http, { url = "https://sync.example.org", api_key = "key", state = state,
        now = tick, foreign = Sync.newForeign(), suwayomi_fallback = true })
end
local function sync() return new_client():syncNow(library, categories) end
local function count_library()
    local n = 0
    for _ in pairs(library) do n = n + 1 end
    return n
end

sync()
local map, n = on_server()
check(n == 33, "first sync uploads 30 + 2 + one of the twin entries, got " .. n)
check(map[kakalot .. "|/manga/twice"].favorite ~= false, "of two entries for one manga, the library one is uploaded")
check(map["2131019126180322627|/series/01WEEB/Weeb"], "a removed source's manga goes up under its Mihon source and url")
check(map["2499283573021220255|/manga/11111111-2222-3333-4444-555555555555"], "MangaDex entry under Mihon's id")
local last_sync = math.floor(state.last_sync_ms / 1000)

-- ------------------------------- restore the phone's backup, phone uploads
-- The phone's entries are older than the Kobo's last sync.
local phone = phone_backup(last_sync - 86400)
do
    -- Through the wire format once, so every value is as a download has it.
    local all = {}
    for _, bm in ipairs(phone.opened) do all[#all + 1] = bm end
    for _, bm in ipairs(phone.bare) do all[#all + 1] = bm end
    local wire = Backup.decode(Backup.encode({ backupManga = all, backupSources = phone.sources }))
    phone.all, phone.sources, phone.opened, phone.bare = wire.backupManga, wire.backupSources, {}, {}
    for i, bm in ipairs(wire.backupManga) do
        local list = i <= 20 and phone.opened or phone.bare
        list[#list + 1] = bm
    end
end
local restored = Backup.toLibrary({ backupManga = phone.all, backupSources = phone.sources }, { suwayomi_fallback = true })
-- Library key and server key of the i-th opened manga.
local function opened(i)
    local bm = phone.opened[i]
    return "suwayomi:" .. bm.source .. ":" .. bm.url, bm.source .. "|" .. bm.url
end
local restored_n = 0
for key, e in pairs(restored.library) do
    check(library[key] == nil and e.favorite == false and not (e.mihon and e.mihon.synced), "restored entry is new: " .. key)
    local any_read = false
    for _, v in pairs(e.read or {}) do any_read = any_read or v end
    check(not any_read, "restored entry has no read chapter")
    library[key] = e
    restored_n = restored_n + 1
end
check(restored_n == 22, "22 manga restored outside the library")
check(library[opened(2)].history and next(library[opened(2)].last_page),
    "an opened manga has history and a page position")

-- The phone merged and uploaded: the server now holds its 22 as well.
local _, _, held = on_server()
for _, bm in ipairs(phone.opened) do held.backupManga[#held.backupManga + 1] = bm end
for _, bm in ipairs(phone.bare) do held.backupManga[#held.backupManga + 1] = bm end
for _, s in ipairs(phone.sources) do held.backupSources[#held.backupSources + 1] = s end
server.blob, server.n = Backup.encode(held), server.n + 1
server.etag = "uuid=" .. server.n
check(select(2, on_server()) == 55, "server holds 55 manga")

-- Read here since: two new library manga, and three only looked at.
for i = 1, 2 do
    local id = "/series/new-" .. i .. "/"
    library[SCANS .. ":" .. id] = entry(SCANS, id, "New " .. i, 2)
end
for i = 1, 3 do
    local id = "/series/browsed-" .. i .. "/"
    library[SCANS .. ":" .. id] = entry(SCANS, id, "Browsed " .. i, 1, { favorite = false })
end
local before_n = count_library()
check(before_n == 34 + 22 + 5, "library holds 61 entries")

-- --------------------------------------------------------------- the sync
local puts = server.puts
local ok, err, _, stats = pcall(sync)
check(ok, "sync with restored manga goes through: " .. tostring(err))
check(server.puts == puts + 1, "one upload")
map, n = on_server()
check(n == 57, "upload holds the server's 55 and the 2 new manga, got " .. n)
for _, bm in ipairs(phone.opened) do
    local up = map[bm.source .. "|" .. bm.url]
    check(up and up.favorite == false, "opened manga kept on the server: " .. bm.title)
    check(#up.chapters == 3 and tonumber(up.chapters[1].lastPageRead) == 4 and not up.chapters[1].read,
        "with its chapters and page position: " .. bm.title)
    check(#up.history == 1, "and its history: " .. bm.title)
end
for _, bm in ipairs(phone.bare) do
    check(map[bm.source .. "|" .. bm.url], "manga with no state kept on the server: " .. bm.title)
end
check(map["3122156392225024195|/series/new-1/"] and map["3122156392225024195|/series/new-2/"], "new manga uploaded")
check(not map["3122156392225024195|/series/browsed-1/"], "a manga only looked at here stays here")
check(map[kakalot .. "|/manga/twice"].favorite ~= false, "the twin entry is still in the library on the server")
check(map["2131019126180322627|/series/01WEEB/Weeb"], "the removed source's manga is still there")
check(count_library() == before_n and stats.added == 0, "nothing added or removed here")
for i = 1, 30 do
    local e = library[SCANS .. ":/series/fav-" .. i .. "/"]
    check(e.favorite and e.read["/series/fav-" .. i .. "/chapter-1/"], "library manga unchanged " .. i)
end
check(library[opened(1)].mihon.synced, "uploaded manga are remembered as synced")
check(not (library[SCANS .. ":/series/browsed-1/"].mihon or {}).synced, "a manga left out is not")

-- Server unchanged since (304): the same manga go up again.
library[SCANS .. ":/series/fav-1/"].read["/series/fav-1/chapter-2/"] = true
sync()
map, n = on_server()
check(n == 57 and map[select(2, opened(7))] and map["3122156392225024195|/series/bare-1/"],
    "next sync, server unchanged: still 57 manga")

-- A manga removed here (no longer held at all) leaves the server.
library[opened(20)] = nil
sync()
map, n = on_server()
check(n == 56 and not map[select(2, opened(20))], "a manga deleted here is removed from the server")

-- A mass removal still stops, and uploads nothing.
for i = 1, 15 do library[opened(i)] = nil end
local blob = server.blob
ok, err = pcall(sync)
check(not ok and tostring(err):find("would remove 15 of 56", 1, true), "mass removal is refused: " .. tostring(err))
check(server.blob == blob, "nothing uploaded")

-- Sync.mergeLibrary (no network) follows the same rule.
do
    local lib = {}
    local conv = Backup.toLibrary({ backupManga = phone.opened, backupSources = phone.sources }, { suwayomi_fallback = true })
    for key, e in pairs(conv.library) do lib[key] = e end
    local st = { last_sync_ms = (last_sync + 1000) * 1000 }
    local _, _, _, merged = Sync.mergeLibrary(lib, {}, { backupManga = phone.opened, backupSources = phone.sources }, st,
        { suwayomi_fallback = true })
    check(#merged.backupManga == 20, "mergeLibrary keeps held manga the other side has")
end

print("sync_restored: " .. count .. " checks passed")
