-- SyncYomi client + SY merge rules against an in-process mock server.
-- Deterministic and offline; tools/manga-tests/sync_live.lua tests a real server.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local HERE = repo .. "/plugins/mangalibrary.koplugin/"
local Sync = dofile(HERE .. "sync.lua")
local Backup = Sync.Backup
local Gzip = Backup.Gzip
local PB = Backup.PB
local json = require("dkjson")

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. message, 2) end
    count = count + 1
end

-- ----------------------------------------------------------- mock server
local function mock_server()
    local server = { blob = nil, etag = nil, n = 0, log = {}, events = {}, v2 = false }
    local http = {}
    function http:request(o)
        local h = {}
        for k, v in pairs(o.headers or {}) do h[k:lower()] = v end
        local path = o.url:match("^https?://[^/]+(/.*)$")
        server.log[#server.log + 1] = { method = o.method, path = path, headers = h, body = o.body }
        assert(h["x-api-token"] == "secret-key", "API token header")
        assert(h["x-device-id"] and #h["x-device-id"] > 8, "device id header")
        assert(o.full, "sync asks for full responses")
        local function reply(code, body, headers)
            local ok = false
            for _, c in ipairs(o.ok_codes or { 200 }) do if c == code then ok = true end end
            if not ok then error("HTTP " .. code .. " from mock", 0) end
            return { code = code, body = body or "", headers = headers or {} }
        end
        if path == "/api/sync/event" then
            server.events[#server.events + 1] = json.decode(o.body).event
            return reply(204)
        elseif path == "/api/sync/v2/capabilities" then
            if server.v2 then return reply(200, '{"version":2}') end
            return reply(404)
        elseif path == "/api/sync/content" and o.method == "GET" then
            if not server.blob then return reply(404) end
            if h["if-none-match"] and h["if-none-match"] == server.etag then return reply(304) end
            return reply(200, server.blob, { ETag = server.etag, ["Content-Type"] = "application/octet-stream" })
        elseif path == "/api/sync/content" and o.method == "PUT" then
            assert(h["content-encoding"] == nil and h["content-type"] == "application/octet-stream",
                "upload is plain protobuf, like the Android clients")
            assert(not Gzip.is_gzip(o.body), "upload body is not gzip")
            if server.before_put then local f = server.before_put; server.before_put = nil; f() end
            if h["if-match"] and h["if-match"] ~= server.etag then return reply(412) end
            server.blob = o.body
            server.n = server.n + 1
            server.etag = "uuid=" .. server.n
            return reply(200, "", { ETag = server.etag })
        elseif path == "/api/sync/v2/merge" and o.method == "POST" then
            assert(server.v2_handler, "v2 handler")
            return reply(200, server.v2_handler(o, h))
        end
        error("unexpected request " .. tostring(o.method) .. " " .. tostring(path))
    end
    server.http = http
    function server:backup() return self.blob and Backup.decode(self.blob) end
    return server
end

local clock = 1764000000
local function tick() clock = clock + 100; return clock end

local function device(server, name)
    local d = { state = {}, library = {}, categories = {}, foreign = Sync.newForeign() }
    d.sync = Sync.new(server.http, { url = "https://sync.example.test/", api_key = "secret-key",
        state = d.state, device_name = name, now = tick, foreign = d.foreign })
    function d:run() return self.sync:syncNow(self.library, self.categories) end
    return d
end

local function md_entry(id, title, chapter_ids, extra)
    local e = { source = "mangadex", favorite = true, date_added = 1763000000,
        manga = { id = id, title = title, url = "https://mangadex.org/title/" .. id, status = "ongoing" },
        categories = {}, chapters = {}, read = {}, bookmarks = {}, last_page = {} }
    for i, cid in ipairs(chapter_ids) do
        e.chapters[i] = { id = cid, title = "Chapter " .. i, number = i }
    end
    for k, v in pairs(extra or {}) do e[k] = v end
    return e
end

-- ------------------------------------------------------------ validation
check(not pcall(Sync.new, {}, { url = "http://lan:8282", api_key = "k" }), "plain http refused by default")
check(pcall(Sync.new, {}, { url = "http://lan:8282", api_key = "k", allow_http = true }), "allow_http for LAN")
check(not pcall(Sync.new, {}, { url = "https://x" }), "API key required")

-- ------------------------------------------------------- v1 round trips
local server = mock_server()
local A = device(server, "Device A")
A.categories = { "Reading", "Webtoons" }
A.library["mangadex:m1"] = md_entry("m1", "One", { "c1", "c2", "c3" },
    { read = { c1 = true }, categories = { "Reading" }, last_page = { c2 = 5 } })
A.library["mangadex:m2"] = md_entry("m2", "Two", { "d1" }, { categories = { "Webtoons" } })
local _, _, stats = A:run()
check(stats.protocol == "v1" and stats.pushed and server.etag == "uuid=1", "first sync uploads to empty server")
check(A.state.etag == "uuid=1" and A.state.last_sync_ms > 0, "etag and last sync stored")
local remote = server:backup()
check(#remote.backupManga == 2 and #remote.backupCategories == 2, "server holds both manga + categories")
local rm1
for _, bm in ipairs(remote.backupManga) do if bm.url == "/manga/m1" then rm1 = bm end end
check(rm1.source == "2499283573021220255" and rm1.version == 1 and rm1.lastModifiedAt > 0, "SY sync fields written")
check(rm1.chapters[1].read and rm1.chapters[1].version == 1 and rm1.chapters[2].lastPageRead == 4, "chapter state + versions")
check(server.events[1] == "SYNC_STARTED" and server.events[#server.events] == "SYNC_SUCCESS", "sync events reported")
local put = server.log[#server.log - 1]
check(put.method == "PUT" and put.headers["if-match"] == nil, "no If-Match when nothing was stored")

local B = device(server, "Device B")
B.library["mangadex:m9"] = md_entry("m9", "Nine", { "z1" }, { read = { z1 = true } })
B:run()
check(B.library["mangadex:m1"] and B.library["mangadex:m1"].read.c1 and B.library["mangadex:m1"].last_page.c2 == 5,
    "device B receives A's manga with read state + progress")
check(B.library["mangadex:m1"].categories[1] == "Reading" and #B.categories == 2, "categories synced")
check(B.library["mangadex:m9"] and #server:backup().backupManga == 3, "B's own manga merged and uploaded")

-- B reads chapter c2 and c3; unchanged server -> 304 path, then If-Match upload
B.library["mangadex:m1"].read.c2 = true
B.library["mangadex:m1"].read.c3 = true
local before = #server.log
B:run()
local get
for i = before + 1, #server.log do
    if server.log[i].method == "GET" and server.log[i].path == "/api/sync/content" then get = server.log[i] end
end
check(get.headers["if-none-match"] == B.state.etag or get.headers["if-none-match"] == "uuid=2", "If-None-Match sent")
check(server.log[#server.log - 1].headers["if-match"] == "uuid=2", "If-Match with last etag")

-- A pulls B's progress: remote chapter version is higher
A:run()
local a1 = A.library["mangadex:m1"]
check(a1.read.c2 and a1.read.c3 and A.library["mangadex:m9"], "A receives B's reads and manga")

-- unread propagates (version wins, not OR)
a1.read.c1 = nil
a1.last_page.c2 = nil
A:run()
B:run()
check(not B.library["mangadex:m1"].read.c1, "un-read propagates to B")
check(B.library["mangadex:m1"].last_page.c2 == nil, "progress reset propagates")

-- un-favourite propagates
B.library["mangadex:m2"].favorite = false
B:run()
A:run()
check(A.library["mangadex:m2"].favorite == false, "removal from library propagates")

-- category deletion propagates by absence
for i, c in ipairs(A.categories) do if c == "Webtoons" then table.remove(A.categories, i) end end
for _, e in pairs(A.library) do
    for i = #(e.categories or {}), 1, -1 do if e.categories[i] == "Webtoons" then table.remove(e.categories, i) end end
end
A:run()
B:run()
local has = false
for _, c in ipairs(B.categories) do if c == "Webtoons" then has = true end end
check(not has, "deleted category removed on B")

-- concurrent upload: 412 then one retry
B.library["mangadex:m1"].bookmarks.c3 = true
server.before_put = function()
    -- another device uploads between B's GET and PUT
    server.n = server.n + 1
    server.etag = "uuid=" .. server.n
end
local _, _, s412 = B:run()
check(s412.pushed and server.etag == B.state.etag, "412 conflict retried and uploaded")
A:run()
check(A.library["mangadex:m1"].bookmarks.c3, "bookmark from B after conflict retry")

-- manga from an extension we do not have survive our uploads
local foreign_bm = { source = "123456789012345678", url = "/foreign/1", title = "Foreign", favorite = true,
    version = 3, lastModifiedAt = clock + 5,
    chapters = { { url = "/fc/1", name = "F1", read = true, version = 2, lastModifiedAt = clock + 5 } } }
local seeded = server:backup()
table.insert(seeded.backupManga, foreign_bm)
table.insert(seeded.backupSources, { sourceId = "123456789012345678", name = "Other Ext" })
server.blob = Backup.encode(seeded)
server.n = server.n + 1
server.etag = "uuid=" .. server.n
A:run()
check(A.foreign.manga["123456789012345678|/foreign/1"], "foreign manga kept in sidecar")
A.library["mangadex:m1"].read.c1 = true
A:run()
A:run()
local kept
for _, bm in ipairs(server:backup().backupManga) do if bm.url == "/foreign/1" then kept = bm end end
check(kept and kept.chapters[1].read and kept.version == 3, "foreign manga still on server after later syncs")
local names = {}
for _, s in ipairs(server:backup().backupSources) do names[s.sourceId] = s.name end
check(names["123456789012345678"] == "Other Ext", "foreign source name kept")

-- sidecar file round trip
local tmp = os.tmpname()
Sync.saveForeign(tmp, A.foreign)
local loaded = Sync.loadForeign(tmp)
check(loaded.manga["123456789012345678|/foreign/1"].title == "Foreign", "foreign sidecar file")
os.remove(tmp)

-- ------------------------------------------------- SY merge rule units
do
    local function bm(url, version, lm, chapters, extra)
        local m = { source = "1", url = url, title = url, version = version, lastModifiedAt = lm,
            chapters = chapters or {}, categories = {} }
        for k, v in pairs(extra or {}) do m[k] = v end
        return m
    end
    local function ch(url, version, lm, read, order)
        return { url = url, name = url, version = version, lastModifiedAt = lm, read = read, sourceOrder = order }
    end
    local localb = { backupManga = {
        bm("/tie", 2, 50, { ch("/t1", 1, 50, true, 0) }, { title = "local tie" }),
        bm("/older", 1, 50, { ch("/o1", 5, 50, true, 0), ch("/o2", 1, 50, false, 1) }),
        bm("/localnew", 1, 200, {}), bm("/localstale", 1, 90, {}),
    }, backupCategories = {
        { name = "Keep", order = 1, uid = "11", version = 2, lastModifiedAt = 50 },
        { name = "Stale", order = 2, uid = "12", version = 1, lastModifiedAt = 50 },
    } }
    local remote = { backupManga = {
        bm("/tie", 2, 60, { ch("/t1", 1, 60, false, 0) }, { title = "remote tie" }),
        bm("/older", 4, 60, { ch("/o1", 3, 60, false, 7), ch("/o2", 2, 60, true, 8), ch("/o3", 1, 160, true, 9), ch("/o4", 1, 60, true, 10) }),
        bm("/remotenew", 1, 300, {}), bm("/remotestale", 1, 80, {}),
    }, backupCategories = {
        { name = "Keep", order = 1, uid = "11", version = 3, lastModifiedAt = 60 },
        { name = "Brand new", order = 3, uid = "13", version = 1, lastModifiedAt = 150 },
    } }
    local merged = Sync.merge(localb, remote, { last_sync_ms = 100 * 1000 })
    local m = {}
    for _, x in ipairs(merged.backupManga) do m[x.url] = x end
    check(m["/tie"].title == "local tie" and m["/tie"].chapters[1].read == true, "version tie: local wins")
    check(m["/older"].title == "/older" and m["/older"].version == 4, "higher remote manga version wins")
    local oc = {}
    for _, c in ipairs(m["/older"].chapters) do oc[c.url] = c end
    check(oc["/o1"].read == true and oc["/o1"].sourceOrder == 7, "local chapter version wins, adopts remote sourceOrder")
    check(oc["/o2"].read == true and oc["/o3"] and not oc["/o4"], "remote chapter version wins; new remote chapter kept, stale one dropped")
    check(m["/localnew"] and m["/remotenew"], "items modified after last sync kept")
    check(not m["/localstale"] and not m["/remotestale"], "one-sided items older than last sync dropped")
    local cats = {}
    for _, c in ipairs(merged.backupCategories) do cats[c.name] = c end
    check(cats.Keep.version == 3 and cats["Brand new"] and not cats.Stale, "category merge rules")
    local first = Sync.merge(localb, remote, { last_sync_ms = 0 })
    check(#first.backupManga == 6, "first sync keeps everything")
end

-- -------------------------------------------------------------- v2 path
do
    local s2 = mock_server()
    s2.v2 = true
    local calls = {}
    s2.v2_handler = function(o, h)
        local body = Backup.decode(Gzip.inflate(o.body))
        calls[#calls + 1] = { headers = h, backup = body }
        local resp = { backupManga = {}, backupCategories = { { name = "Reading", order = 1, uid = "77", version = 4 } },
            backupSources = { { sourceId = "2499283573021220255", name = "MangaDex" } } }
        if #calls == 1 then
            -- server knows another device's manga and a newer read of ours
            table.insert(resp.backupManga, { source = "2499283573021220255", url = "/manga/srv", title = "From server",
                favorite = true, version = 2, lastModifiedAt = 10,
                chapters = { { url = "/chapter/s1", name = "S1", read = true, version = 1 } } })
            s2.next_headers = { ["X-Sync-Cursor"] = "41", ["X-Sync-Changed"] = "true" }
        elseif #calls == 2 then
            s2.next_headers = { ["X-Sync-Cursor"] = "42", ["X-Sync-Changed"] = "false" }
        else
            resp.deletions = { { kind = "manga", key = "2499283573021220255|/manga/srv", seq = 50, at = clock + 1000 } }
            s2.next_headers = { ["X-Sync-Cursor"] = "50", ["X-Sync-Changed"] = "true",
                ["X-Sync-Full-Requested"] = "true" }
        end
        return Backup.encode(resp)
    end
    local orig = s2.http.request
    function s2.http:request(o)
        local res = orig(self, o)
        if o.url:find("/v2/merge", 1, true) then res.headers = s2.next_headers end
        return res
    end
    local D = device(s2, "V2 device")
    D.categories = { "Reading", "Old" }
    D.library["mangadex:a"] = md_entry("a", "Alpha", { "a1", "a2" }, { read = { a1 = true }, categories = { "Reading" } })
    D.library["mangadex:b"] = md_entry("b", "Beta", { "b1" })
    local _, _, st = D:run()
    check(st.protocol == "v2" and D.state.cursor == 41, "v2 merge stores cursor")
    check(calls[1].headers["x-sync-full"] == "true" and calls[1].headers["x-sync-cursor"] == "0", "first v2 sync is full")
    check(#calls[1].backup.backupManga == 2, "full upload carries the library")
    check(D.library["mangadex:srv"] and D.library["mangadex:srv"].read.s1, "server-sent manga restored")
    check(#D.categories == 1 and D.categories[1] == "Reading", "categories absent from response deleted")
    -- delta: only the changed manga, only changed chapters
    D.library["mangadex:a"].read.a2 = true
    D:run()
    check(calls[2].headers["x-sync-full"] == "false" and calls[2].headers["x-sync-cursor"] == "41", "delta sync")
    local up = calls[2].backup.backupManga
    check(#up == 1 and up[1].url == "/manga/a" and #up[1].chapters == 1 and up[1].chapters[1].url == "/chapter/a2",
        "delta carries only the changed chapter")
    check(D.state.cursor == 42, "unchanged response still advances cursor")
    -- deleted category uid travels in the header; tombstone removes manga
    D.categories = {}
    D:run()
    check(calls[3].headers["x-sync-deleted-categories"] == "77", "deleted category uid sent")
    check(not D.library["mangadex:srv"] and D.state.full_requested == true, "manga tombstone + full requested")
    check(#D.state.pending_deleted_categories == 0, "pending deletions cleared after 200")
end

-- errors surface and are reported
do
    local s3 = mock_server()
    local bad = device(s3, "Bad")
    s3.blob = "not a protobuf \255\255"
    s3.etag = "uuid=x"
    bad.library["mangadex:q"] = md_entry("q", "Q", { "q1" })
    local okb, errb = pcall(bad.run, bad)
    check(not okb and tostring(errb):find("could not be read") and s3.blob == "not a protobuf \255\255",
        "unreadable remote data stops the sync and is left untouched")
    local s4 = mock_server()
    s4.http.request = function() error("HTTP 401 from sync.example.test", 0) end
    local d4 = device(s4, "Unauthorized")
    local ok, err = pcall(d4.run, d4)
    check(not ok and tostring(err):find("401"), "HTTP errors propagate")
end

-- ------------------------------------------- entries outside the library
do
    -- A manga removed from the phone's library but with reading history must
    -- survive this device's syncs (Mihon keeps such entries in its backups).
    local s5 = mock_server()
    local phone = device(s5, "Phone")
    phone.library["mangadex:fav"] = md_entry("fav", "Fav", { "f1" })
    phone.library["mangadex:old"] = md_entry("old", "Old", { "o1", "o2" }, { favorite = false, read = { o1 = true } })
    phone:run()
    local kobo = device(s5, "Kobo")
    kobo:run()
    check(kobo.library["mangadex:old"] and kobo.library["mangadex:old"].favorite == false,
        "non-library entry with history is kept on the device")
    kobo.library["mangadex:fav"].read.f1 = true
    kobo:run() -- server data unchanged since the last pull (304)
    local urls = {}
    for _, bm in ipairs(s5:backup().backupManga) do urls[bm.url] = bm end
    check(urls["/manga/old"] and urls["/manga/old"].chapters[1].read, "second sync still uploads the non-library entry")
    -- Guard: an upload that would drop many manga is refused, even after a 304.
    local s6 = mock_server()
    local big = device(s6, "Big")
    for i = 1, 40 do big.library["mangadex:b" .. i] = md_entry("b" .. i, "B" .. i, { "x" .. i }) end
    big:run()
    for i = 1, 30 do big.library["mangadex:b" .. i] = nil end
    local before_blob = s6.blob
    local okg, errg = pcall(big.run, big)
    check(not okg and tostring(errg):find("would remove") and s6.blob == before_blob,
        "upload that would drop many manga is refused")
end

-- A new device whose categories came from a Mihon backup import: its first
-- sync must keep the server's (Mihon's) order, ids and sort flags.
do
    local s7 = mock_server()
    s7.blob = Backup.encode({ backupManga = {
        { source = "2499283573021220255", url = "/manga/q1", title = "Q", favorite = true, categories = { 0 } } },
        backupCategories = { { name = "Fav", order = 0, id = 1, flags = 4 }, { name = "Done", order = 1, id = 2, flags = 4 } } })
    s7.etag = "uuid=seed"
    local K = device(s7, "Kobo")
    K.categories = { "Fav", "Done" }
    K.library["mangadex:q1"] = md_entry("q1", "Q", { "q1c1" }, { categories = { "Fav" } })
    K:run()
    local cats = {}
    for _, c in ipairs(s7:backup().backupCategories) do cats[c.name] = c end
    check((cats.Fav.order or 0) == 0 and cats.Done.order == 1 and cats.Fav.id == 1 and cats.Done.flags == 4,
        "first sync keeps Mihon's category order, id and flags")
    local q = s7:backup().backupManga[1]
    check(q.categories and (q.categories[1] or 0) == 0, "manga still points at Mihon's category order")
    K:run()
    cats = {}
    for _, c in ipairs(s7:backup().backupCategories) do cats[c.name] = c end
    check((cats.Fav.order or 0) == 0 and cats.Done.flags == 4, "and keeps them on the next sync")
end


-- Nothing changed anywhere: a sync downloads nothing and uploads nothing.
do
    local srv = mock_server()
    local D = device(srv, "Device D")
    D.library["mangadex:u1"] = md_entry("u1", "Unchanged", { "c1", "c2" }, { read = { c1 = true } })
    D:run()
    local puts = srv.n
    local _, _, st = D:run()
    check(srv.n == puts and st.skipped_upload and st.uploaded == 0, "unchanged library: second sync does not upload")
    D:run()
    check(srv.n == puts, "and the third neither")
    D.library["mangadex:u1"].read.c2 = true
    _, _, st = D:run()
    check(srv.n == puts + 1 and not st.skipped_upload, "a chapter read afterwards uploads")
    -- A failed upload is retried even though the stamp already saw the change.
    D.library["mangadex:u1"].read.c1 = nil
    local real_push = srv.before_put
    srv.before_put = function() error("network down", 0) end
    check(not pcall(D.run, D), "failing upload errors")
    srv.before_put = nil
    local n = srv.n
    D:run()
    check(srv.n == n + 1, "change is uploaded after a failed attempt")
    -- Another device's upload is still downloaded and merged.
    local E = device(srv, "Device E")
    E:run()
    E.library["mangadex:u1"].read.c2 = true
    E:run()
    D:run()
    check(D.library["mangadex:u1"].read.c2, "other device's change still arrives")
end

print("sync: " .. count .. " checks passed")
