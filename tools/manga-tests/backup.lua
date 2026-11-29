-- Mihon backup (.tachibk) codec + library mapping. Deterministic, offline.
-- Writes BACKUP_FIXTURE=<path> / BACKUP_EXPORT=<path> / BACKUP_EXPECT=<json>
-- for the independent Python decoder (tools/manga-tests/backup_check.py).
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local HERE = repo .. "/plugins/mangalibrary.koplugin/"
local PB = dofile(HERE .. "protobuf.lua")
local Gzip = dofile(HERE .. "gzip.lua")
local Backup = dofile(HERE .. "backup.lua")
local json = require("dkjson")
local lfs = require("libs/libkoreader-lfs")

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. message, 2) end
    count = count + 1
end
local function deep_equal(a, b, path)
    path = path or "root"
    if type(a) ~= type(b) then return false, path .. ": " .. type(a) .. " vs " .. type(b) end
    if type(a) ~= "table" then
        if a ~= b then return false, path .. ": " .. tostring(a) .. " vs " .. tostring(b) end
        return true
    end
    for k, v in pairs(a) do
        local ok, err = deep_equal(v, b[k], path .. "." .. tostring(k))
        if not ok then return false, err end
    end
    for k in pairs(b) do
        if a[k] == nil then return false, path .. "." .. tostring(k) .. " missing on left" end
    end
    return true
end

local root = os.tmpname()
os.remove(root)
assert(lfs.mkdir(root))
local function progress(fmt, ...) print(string.format(fmt, ...)); io.stdout:flush() end

-- ------------------------------------------------------------ protobuf unit
do
    local S = PB.message("T", {
        { 1, "id", "int64s" }, { 2, "neg", "int32" }, { 3, "ts", "int64" }, { 4, "f", "float" },
        { 5, "list", "int64", repeated = true }, { 6, "z", "sint64" }, { 7, "flag", "bool" },
        { 8, "big", "int64" }, { 9, "fx", "fixed64" }, { 10, "d", "double" },
    })
    local m = { id = "-4611686018427387905", neg = -1, ts = 1764374400123, f = 0.1,
        list = { 0, 1, 127, 128, 16384, -2 }, z = -1, flag = false,
        big = "9007199254740993", fx = "18446744073709551615", d = -2.5 }
    local enc = PB.encode(S, m)
    local d = PB.decode(S, enc)
    check(d.id == m.id, "64-bit negative id survives as decimal string")
    check(d.neg == -1 and d.ts == m.ts and d.flag == false, "int32 -1, ms timestamp, false bool")
    check(math.abs(d.f - 0.1) < 1e-7 and d.d == -2.5, "float32/double values")
    check(deep_equal(d.list, m.list), "repeated int64 incl. negative")
    check(d.big == "9007199254740993", "int64 above 2^53 stays exact as a string")
    check(d.fx == "18446744073709551615", "fixed64 max unsigned")
    check(d.z == -1, "zigzag sint64")
    check(PB.encode(S, d) == enc, "re-encoding decoded message is byte identical")
    -- int32 -1 must be the 10-byte sign-extended varint protobuf requires
    check(PB.encode(PB.message("N", { { 1, "v", "int32" } }), { v = -1 })
        == "\8\255\255\255\255\255\255\255\255\255\1", "negative int32 wire format")
    -- packed repeated (proto3 default in other encoders) decodes too
    local packed = PB.decode(S, "\42\4\1\2\128\1")
    check(deep_equal(packed.list, { 1, 2, 128 }), "packed repeated varints")
    -- unknown fields preserved verbatim
    local withx = enc .. "\250\6\3abc" .. "\136\7\42"
    local dx = PB.decode(S, withx)
    check(#dx._unknown == 2 and PB.encode(S, dx) == withx, "unknown fields round-trip")
    check(not pcall(PB.decode, S, "\10\5ab"), "truncated input raises")
    check(Backup.sourceId("MangaDex", "en", 1) == "2499283573021220255", "Mihon generateId(MangaDex/en)")
    check(Backup.sourceId("Weeb Central", "en", 1) == "2131019126180322627", "Mihon generateId(Weeb Central/en)")
end

-- ------------------------------------------------------------------ gzip
do
    local data = {}
    for i = 1, 20000 do data[i] = string.format("line %d %s\n", i, string.rep("x", i % 37)) end
    data = table.concat(data)
    local gz = Gzip.deflate(data)
    check(Gzip.is_gzip(gz) and #gz < #data / 4, "gzip output has magic and compresses")
    check(Gzip.inflate(gz) == data, "inflate(deflate(x)) == x")
    check(Gzip.inflate(gz .. Gzip.deflate("tail")) == data .. "tail", "concatenated members")
    check(not pcall(Gzip.inflate, gz:sub(1, 100)), "truncated gzip raises")
    check(not pcall(Gzip.inflate, gz, 1000), "output size limit enforced")
end

-- ------------------------------------------------------ synthetic fixture
local MD = "2499283573021220255"   -- MangaDex (en)
local MD_ES = Backup.sourceId("MangaDex", "es-419", 1)
local WC = "2131019126180322627"   -- Weeb Central
local FOREIGN = "9223372036854775807" -- max Long, an extension we lack
local function uuid(n) return string.format("%08x-0000-4000-8000-%012x", n, n) end
local SY_CUSTOM_TITLE = PB.encode_record(800, "string", "My custom title")
local PREFS = PB.encode_record(104, "bytes", "\10\4key1\18\2\8\1") -- opaque BackupPreference
local function chapters(prefix, ids, opts)
    local list = {}
    for i, id in ipairs(ids) do
        list[i] = {
            url = prefix .. id, name = "Ch. " .. i .. " - Title " .. id,
            scanlator = (i % 2 == 0) and "Group A" or nil,
            read = i <= (opts.read or 0), bookmark = i == opts.bookmark,
            lastPageRead = (i == (opts.read or 0) + 1) and 7 or 0,
            dateFetch = 1764000000000 + i, dateUpload = 1700000000000 + i * 86400000,
            chapterNumber = (i == 3) and 2.5 or i, sourceOrder = #ids - i,
        }
    end
    return list
end
local fixture = {
    backupCategories = {
        { name = "Reading", order = 1, id = 3, flags = 0 },
        { name = "Plan to read", order = 2, id = 4, flags = 64 },
        { name = "Webtoons", order = 3, id = 5 },
    },
    backupSources = {
        { name = "MangaDex", sourceId = MD }, { name = "MangaDex", sourceId = MD_ES },
        { name = "Weeb Central", sourceId = WC }, { name = "Some Extension", sourceId = FOREIGN },
    },
    backupManga = {
        {
            source = MD, url = "/manga/" .. uuid(1), title = "Dex One", author = "A. Author",
            artist = "B. Artist", description = "Line1\nLine2 \"quoted\" ✓", genre = { "Action", "Drama" },
            status = 1, thumbnailUrl = "https://uploads.mangadex.org/covers/x/cover.jpg",
            dateAdded = 1764374400123, viewer_flags = 2 + 16, chapterFlags = 0x100,
            chapters = chapters("/chapter/", { uuid(101), uuid(102), uuid(103), uuid(104) }, { read = 2, bookmark = 4 }),
            categories = { 1, 3 },
            tracking = {
                { syncId = 2, libraryId = 0, mediaId = 30013, trackingUrl = "https://anilist.co/manga/30013",
                  title = "Dex One", lastChapterRead = 2, totalChapters = 120, score = 85, status = 1,
                  startedReadingDate = 1764374400000 },
                { syncId = 1, libraryId = 0, mediaId = 2, title = "Dex One", lastChapterRead = 2,
                  status = 6, private = true },
            },
            favorite = true,
            history = { { url = "/chapter/" .. uuid(102), lastRead = 1764460800456, readDuration = 600000 } },
            updateStrategy = 0, notes = "note ✓", initialized = true, memo = "{\"k\":1}",
            [PB.UNKNOWN] = { SY_CUSTOM_TITLE },
        },
        {
            source = WC, url = "/series/01J76XYZ/Some-Webtoon", title = "Some Webtoon", status = 2,
            dateAdded = 1700000000000, viewer_flags = 4,
            chapters = chapters("/chapters/", { "01JA", "01JB" }, { read = 1 }),
            categories = { 3 }, favorite = true,
        },
        {   -- browsed but not in library: Mihon's "read entries" option
            source = MD, url = "/manga/" .. uuid(2), title = "Dex Browsed", favorite = false,
            chapters = chapters("/chapter/", { uuid(201) }, { read = 1 }),
        },
        {   -- other-language MangaDex: maps to our mangadex too
            source = MD_ES, url = "/manga/" .. uuid(3), title = "Dex ES", favorite = true, status = 6,
            chapters = chapters("/chapter/", { uuid(301) }, {}),
        },
        {
            source = FOREIGN, url = "/title/abc?x=1", title = "Foreign", favorite = true, status = 5,
            chapters = chapters("/read/", { "c1", "c2", "c3" }, { read = 3 }),
            categories = { 2 },
            tracking = { { syncId = 7, libraryId = 0, mediaId = 123456789012, status = 1 } },
        },
    },
    [PB.UNKNOWN] = { PREFS },
}

local fixture_path = root .. "/app.mihon_2026-11-28_21-00.tachibk"
Backup.write(fixture_path, fixture)
local raw = assert(io.open(fixture_path, "rb")):read("*a")
check(Gzip.is_gzip(raw), "fixture is gzip like Mihon writes")

-- read -> equal; write -> read -> equal (codec round trip)
local decoded = Backup.read(fixture_path)
local ok, err = deep_equal(fixture, decoded)
check(ok, "decoded fixture equals source table: " .. tostring(err))
local again_path = root .. "/again.tachibk"
Backup.write(again_path, decoded)
local again = Backup.read(again_path)
ok, err = deep_equal(decoded, again)
check(ok, "read -> write -> read is stable: " .. tostring(err))
check(Backup.encode(again) == Gzip.inflate(raw), "encoded bytes identical after round trip")
-- uncompressed protobuf is accepted too (Mihon sniffs the gzip magic)
local plain_path = root .. "/plain.proto"
local fh = assert(io.open(plain_path, "wb")); fh:write(Backup.encode(fixture)); fh:close()
check(deep_equal(Backup.read(plain_path), decoded), "plain protobuf backup accepted")
check(not pcall(Backup.read, root .. "/missing.tachibk"), "missing file raises")

-- ------------------------------------------------------------ toLibrary
local conv = Backup.toLibrary(decoded)
local lib = conv.library
check(deep_equal(conv.categories, { "Reading", "Plan to read", "Webtoons" }), "category names by order")
local dex = lib["mangadex:" .. uuid(1)]
check(dex and dex.source == "mangadex" and dex.manga.id == uuid(1), "MangaDex url -> our uuid id")
check(dex.manga.url == "https://mangadex.org/title/" .. uuid(1), "MangaDex web url")
check(dex.mihon.source_id == MD and dex.mihon.url == "/manga/" .. uuid(1), "original Mihon ids kept")
check(dex.favorite == true and dex.date_added == 1764374400, "favorite + dateAdded ms -> s")
check(dex.manga.status == "ongoing" and dex.manga.genres[2] == "Drama", "status + genres")
check(deep_equal(dex.categories, { "Reading", "Webtoons" }), "manga categories by order")
check(dex.viewer == "rtl", "viewer_flags low bits -> rtl")
check(#dex.chapters == 4 and dex.chapters[1].id == uuid(101)
    and dex.chapters[1].url == "https://mangadex.org/chapter/" .. uuid(101)
    and dex.chapters[1].mihon_url == "/chapter/" .. uuid(101), "chapter ids and urls")
check(dex.read[uuid(101)] and dex.read[uuid(102)] and not dex.read[uuid(103)], "read flags")
check(dex.bookmarks[uuid(104)] and dex.last_page[uuid(103)] == 8, "bookmark + lastPageRead (0-based) -> page 8")
check(dex.chapters[3].number == 2.5 and dex.chapters[2].scanlator == "Group A", "chapter number + scanlator")
check(dex.chapters[1].date_upload == 1700086400, "dateUpload ms -> s")
check(dex.history and dex.history.chapter_id == uuid(102) and dex.history.time == 1764460800, "history")
check(dex.trackers.anilist and dex.trackers.anilist.remote_id == 30013
    and dex.trackers.anilist.status == "reading" and dex.trackers.anilist.score == 85
    and dex.trackers.anilist.total_chapters == 120, "AniList tracking")
check(dex.trackers.mal and dex.trackers.mal.status == "plan_to_read" and dex.trackers.mal.mihon.private == true,
    "MAL status 6 = plan_to_read, private flag kept")
local wc = lib["weebcentral:01J76XYZ"]
check(wc and wc.manga.url == "https://weebcentral.com/series/01J76XYZ/Some-Webtoon", "WeebCentral series id")
check(wc.chapters[1].id == "01JA" and wc.chapters[1].url == "https://weebcentral.com/chapters/01JA", "WeebCentral chapter id")
check(wc.viewer == "webtoon" and wc.manga.status == "completed", "webtoon viewer + completed")
check(lib["mangadex:" .. uuid(2)] and lib["mangadex:" .. uuid(2)].favorite == false, "non-library entry kept as browsed")
check(lib["mangadex:" .. uuid(3)] and lib["mangadex:" .. uuid(3)].manga.status == "hiatus", "MangaDex es-419 resolved by name")
check(#conv.unknown_sources == 1 and conv.unknown_sources[1].id == FOREIGN
    and conv.unknown_sources[1].name == "Some Extension" and conv.unknown_sources[1].count == 1, "unknown source listed")
check(#conv.unresolved_manga == 1 and conv.stats.skipped == 1, "unresolved manga reported")
check(conv.stats.manga == 4 and conv.stats.chapters == 11, "stats")

-- resolve hook and Suwayomi fallback
local seen_hook
local conv2 = Backup.toLibrary(decoded, { resolve_source = function(id, name)
    seen_hook = seen_hook or (id == FOREIGN and name == "Some Extension")
    if id == FOREIGN then return "suwayomi:" .. id end
    return Backup.defaultResolve(id, name)
end })
check(seen_hook, "resolve_source receives decimal id + source name")
local f = conv2.library["suwayomi:" .. FOREIGN .. ":/title/abc?x=1"]
check(f and f.chapters[1].id == "/read/c1" and f.read["/read/c3"], "unknown source keeps Mihon urls as ids")
check(f.trackers.mangaupdates.remote_id == 123456789012, "MangaUpdates id > 2^31")
-- Restore keeps manga of sources this device lacks (as "mihon:<id>"),
-- lists the source, and exports them back unchanged.
do
    local kept = Backup.toLibrary(decoded, { keep_unresolved = true })
    local k = kept.library["mihon:" .. FOREIGN .. ":/title/abc?x=1"]
    check(k and k.favorite and k.read["/read/c3"] and k.chapters[1].id == "/read/c1",
        "unknown-source manga kept in the library with its read state")
    check(#kept.unknown_sources == 1 and kept.unknown_sources[1].kept and kept.unknown_sources[1].count == 1,
        "kept source still listed for the user")
    check(#kept.unresolved_manga == 0, "nothing left unresolved when kept")
    local back = Backup.fromLibrary({ ["mihon:" .. FOREIGN .. ":/title/abc?x=1"] = k }, {}, {})
    local bm = back.backupManga[1]
    check(bm and tostring(bm.source) == FOREIGN and bm.url == "/title/abc?x=1",
        "kept manga export with their Mihon source and URL")
end
local conv3 = Backup.toLibrary(decoded, { suwayomi_fallback = true })
check(conv3.library["suwayomi:" .. FOREIGN .. ":/title/abc?x=1"], "suwayomi_fallback option")
-- Added on the Kobo through Suwayomi: ids are the extension's own URLs and
-- go back to Mihon unchanged (not the web links).
do
    local fresh = { ["suwayomi:" .. FOREIGN .. ":/title/new"] = {
        source = "suwayomi:" .. FOREIGN, favorite = true, categories = {},
        manga = { id = "/title/new", title = "New one", url = "https://site.test/web/new-one", suwayomi_id = "12" },
        chapters = { { id = "/read/n2", url = "https://site.test/web/n2", title = "Ch 2", number = 2, suwayomi_id = "8" },
                     { id = "/read/n1", url = "https://site.test/web/n1", title = "Ch 1", number = 1, suwayomi_id = "7" } },
        read = { ["/read/n1"] = true }, bookmarks = {}, last_page = {}, trackers = {},
    } }
    local out = Backup.fromLibrary(fresh, {}, {})
    local bm = out.backupManga[1]
    local urls, read = {}, {}
    for _, c in ipairs(bm.chapters or {}) do urls[#urls + 1] = c.url; read[c.url] = c.read end
    table.sort(urls)
    check(tostring(bm.source) == FOREIGN and bm.url == "/title/new", "Suwayomi manga exported with its source URL")
    check(urls[1] == "/read/n1" and urls[2] == "/read/n2" and read["/read/n1"] and not read["/read/n2"],
        "Suwayomi chapters exported with their source URLs and read state")
end

-- ---------------------------------------------------------- fromLibrary
local exported = Backup.fromLibrary(conv2.library, conv2.categories, {
    category_meta = conv2.category_meta, root_unknown_hex = conv2.root_unknown_hex })
local export_path = root .. "/export.tachibk"
Backup.write(export_path, exported)
local back = Backup.read(export_path)
local by_key = {}
for _, bm in ipairs(back.backupManga) do by_key[bm.source .. "|" .. bm.url] = bm end
for _, orig in ipairs(fixture.backupManga) do
    local bm = by_key[orig.source .. "|" .. orig.url]
    check(bm, "exported entry " .. orig.title)
    check(bm.title == orig.title and (bm.favorite ~= false) == (orig.favorite ~= false), "title/favorite " .. orig.title)
    check((bm.status or 0) == (orig.status or 0), "status " .. orig.title)
    check(#bm.chapters == #orig.chapters, "chapter count " .. orig.title)
    local oc = {}
    for _, c in ipairs(orig.chapters) do oc[c.url] = c end
    for _, c in ipairs(bm.chapters) do
        local o = oc[c.url]
        check(o, "chapter url preserved " .. c.url)
        check((c.read or false) == (o.read or false) and (c.bookmark or false) == (o.bookmark or false)
            and (c.lastPageRead or 0) == (o.lastPageRead or 0), "chapter state " .. c.url)
        check(c.chapterNumber == o.chapterNumber and c.name == o.name and c.sourceOrder == o.sourceOrder
            and c.dateFetch == o.dateFetch and c.dateUpload == o.dateUpload, "chapter fields " .. c.url)
    end
    check(#(bm.history or {}) == #(orig.history or {}), "history count " .. orig.title)
    check(#(bm.tracking or {}) == #(orig.tracking or {}), "tracking count " .. orig.title)
end
local bdex = by_key[MD .. "|/manga/" .. uuid(1)]
check(bdex.viewer_flags == 18 and bdex.chapterFlags == 0x100 and bdex.notes == "note ✓"
    and bdex.memo == "{\"k\":1}" and bdex.dateAdded == 1764374400123, "Mihon-only manga fields preserved")
check(bdex._unknown and bdex._unknown[1] == SY_CUSTOM_TITLE, "fork field (SY customTitle) preserved")
check(bdex.history[1].lastRead == 1764460800456 and bdex.history[1].readDuration == 600000, "history exact ms")
local cats = {}
for _, c in ipairs(back.backupCategories) do cats[c.order] = c.name end
local dcats = {}
for _, o in ipairs(bdex.categories) do dcats[#dcats + 1] = cats[o] end
check(deep_equal(dcats, { "Reading", "Webtoons" }), "category membership by order")
check(back._unknown and back._unknown[1] == PREFS, "backup preferences preserved")
local anilist
for _, t in ipairs(bdex.tracking) do if t.syncId == 2 then anilist = t end end
check(anilist and anilist.mediaId == 30013 and anilist.score == 85 and anilist.status == 1
    and anilist.startedReadingDate == 1764374400000 and anilist.trackingUrl:find("anilist"), "tracking fields")
local srcs = {}
for _, s in ipairs(back.backupSources) do srcs[s.sourceId] = s.name end
check(srcs[MD] == "MangaDex" and srcs[WC] == "Weeb Central" and srcs[FOREIGN] == "Some Extension", "backupSources")

-- a library that never came from Mihon exports with derived Mihon ids
local native = {
    ["mangadex:" .. uuid(9)] = {
        source = "mangadex", favorite = true, date_added = 1764000000,
        manga = { id = uuid(9), title = "Native", url = "https://mangadex.org/title/" .. uuid(9), status = "completed" },
        categories = { "Fresh" },
        chapters = { { id = uuid(901), title = "Ch 1", number = 1, date_upload = 1760000000 },
                     { id = uuid(902), title = "Ch 2", number = 2 } },
        read = { [uuid(901)] = true }, last_page = { [uuid(902)] = 3 },
        history = { chapter_id = uuid(901), time = 1764000100 },
        trackers = { anilist = { remote_id = 77, status = "completed", progress = 2, score = 90 } },
        viewer = "webtoon",
    },
    ["weebcentral:01XYZ"] = {
        source = "weebcentral", favorite = true,
        manga = { id = "01XYZ", title = "WC Native", url = "https://weebcentral.com/series/01XYZ/WC-Native" },
        chapters = { { id = "01C1", title = "Chapter 1", url = "https://weebcentral.com/chapters/01C1", number = 1 } },
        read = { ["01C1"] = true },
    },
    ["localonly:x"] = { source = "localonly", favorite = true, manga = { id = "x", title = "skip" } },
}
local nb, skipped = Backup.fromLibrary(native, { "Fresh" })
check(#nb.backupManga == 2 and #skipped == 1 and skipped[1] == "localonly:x", "unmappable source skipped")
local nd
for _, bm in ipairs(nb.backupManga) do if bm.source == MD then nd = bm end end
check(nd.url == "/manga/" .. uuid(9) and nd.chapters[1].url == "/chapter/" .. uuid(901), "derived MangaDex urls")
check(nd.chapters[2].lastPageRead == 2 and nd.status == 2 and nd.viewer_flags == 4, "derived state fields")
check(nd.history[1].url == "/chapter/" .. uuid(901) and nd.history[1].lastRead == 1764000100000, "derived history")
check(nd.tracking[1].syncId == 2 and nd.tracking[1].status == 2 and nd.tracking[1].mediaId == 77, "derived tracking")
check(#nb.backupCategories == 1 and nd.categories[1] == nb.backupCategories[1].order, "derived category")
for _, bm in ipairs(nb.backupManga) do
    if bm.source == WC then
        check(bm.url == "/series/01XYZ/WC-Native" and bm.chapters[1].url == "/chapters/01C1", "derived WeebCentral urls")
    end
end
local native_path = root .. "/native.tachibk"
Backup.write(native_path, nb)
-- toLibrary(fromLibrary(x)) keeps the reading state
local re = Backup.toLibrary(Backup.read(native_path)).library["mangadex:" .. uuid(9)]
check(re.read[uuid(901)] and re.last_page[uuid(902)] == 3 and re.history.time == 1764000100
    and re.viewer == "webtoon" and re.categories[1] == "Fresh", "native -> backup -> native")

-- importFile merges into an existing library
local existing = { ["mangadex:" .. uuid(1)] = { source = "mangadex", favorite = true,
    manga = { id = uuid(1), title = "Dex One" }, read = { [uuid(104)] = true }, chapters = {} } }
local merged_lib, merged_cats, report = Backup.importFile(fixture_path, existing, { "Mine" })
local m1 = merged_lib["mangadex:" .. uuid(1)]
check(m1.read[uuid(104)] and m1.read[uuid(101)] and report.stats.updated == 1 and report.stats.added == 3,
    "importFile ORs read state into existing entries")
check(merged_cats[1] == "Mine" and #merged_cats == 4, "importFile appends new categories")

-- ------------------------------------------------- larger library timing
do
    local big = { backupManga = {}, backupCategories = fixture.backupCategories, backupSources = fixture.backupSources }
    local N, C = 400, 120
    local t0 = os.clock()
    for i = 1, N do
        local ids = {}
        for j = 1, C do ids[j] = uuid(i * 1000 + j) end
        big.backupManga[i] = { source = MD, url = "/manga/" .. uuid(i), title = "Big " .. i,
            description = string.rep("Lorem ipsum ", 20), genre = { "A", "B", "C" }, favorite = true,
            chapters = chapters("/chapter/", ids, { read = i % C }), categories = { 1 } }
        if i % 100 == 0 then progress("[backup] building synthetic library %d/%d", i, N) end
    end
    local path = root .. "/big.tachibk"
    Backup.write(path, big)
    local size = lfs.attributes(path, "size")
    local t1 = os.clock()
    local rb = Backup.read(path)
    local t2 = os.clock()
    local c = Backup.toLibrary(rb)
    local t3 = os.clock()
    progress("[backup] %d manga x %d chapters: gzip %d KiB, encode+write %.2fs, read %.2fs, toLibrary %.2fs",
        N, C, math.floor(size / 1024), t1 - t0, t2 - t1, t3 - t2)
    check(#rb.backupManga == N and c.stats.chapters == N * C, "large backup decodes fully")
    os.remove(path)
end

-- optional: a real backup from Mihon/SY (e.g. SyncYomi's internal/backup/testdata/
-- backup_scrubbed.tachibk); never commit personal backups.
local real = os.getenv("MANGA_REAL_TACHIBK")
if real and lfs.attributes(real, "mode") == "file" then
    local rb = Backup.read(real)
    local rc = Backup.toLibrary(rb)
    local out = Backup.fromLibrary(rc.library, rc.categories, { category_meta = rc.category_meta,
        root_unknown_hex = rc.root_unknown_hex, extra_manga = rc.unresolved_manga })
    local function states(bk)
        local st, n = {}, 0
        for _, bm in ipairs(bk.backupManga) do
            for _, c in ipairs(bm.chapters or {}) do
                n = n + 1
                st[bm.source .. "|" .. bm.url .. "|" .. c.url] = tostring(c.read or false)
                    .. tostring(c.bookmark or false) .. tostring(c.lastPageRead or 0)
            end
        end
        return st, n
    end
    local a, na = states(rb)
    local b2, nb = states(out)
    check(na == nb and deep_equal(a, b2), "real backup: library round trip keeps every chapter state")
    local rpath = root .. "/real-export.tachibk"
    Backup.write(rpath, out)
    print("BACKUP_REAL=" .. real .. "|" .. rpath)
    progress("[backup] real backup %s: %d manga, %d chapters, %d mapped", real, #rb.backupManga, na, rc.stats.manga)
end

local expect = {
    fixture = { manga = #fixture.backupManga, sources = { MD, MD_ES, WC, FOREIGN },
        titles = {}, chapters = 0, read = 0 },
    export = { manga = #back.backupManga },
}
for _, bm in ipairs(fixture.backupManga) do
    expect.fixture.titles[#expect.fixture.titles + 1] = bm.title
    for _, c in ipairs(bm.chapters) do
        expect.fixture.chapters = expect.fixture.chapters + 1
        if c.read then expect.fixture.read = expect.fixture.read + 1 end
    end
end
local expect_path = root .. "/expect.json"
fh = assert(io.open(expect_path, "w")); fh:write(json.encode(expect)); fh:close()
print("BACKUP_FIXTURE=" .. fixture_path)
print("BACKUP_EXPORT=" .. export_path)
print("BACKUP_NATIVE=" .. native_path)
print("BACKUP_EXPECT=" .. expect_path)
print("backup: " .. count .. " checks passed")
