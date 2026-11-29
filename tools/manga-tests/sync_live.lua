-- Live test against a real SyncYomi server through the plugin's http.lua.
-- Not part of run.py (needs a server). Usage:
--   SYNCYOMI_URL=http://127.0.0.1:8283 SYNCYOMI_KEY=<api key> \
--     ./luajit -lsetupkoenv tools/manga-tests/sync_live.lua <repo>
-- Use a throwaway API key: the test overwrites that key's sync data.
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local HERE = repo .. "/plugins/mangalibrary.koplugin/"
local HTTP = dofile(HERE .. "http.lua")
local Sync = dofile(HERE .. "sync.lua")
local Backup = Sync.Backup

local url, key = os.getenv("SYNCYOMI_URL"), os.getenv("SYNCYOMI_KEY")
if not url or not key then
    print("sync_live: SYNCYOMI_URL / SYNCYOMI_KEY not set, skipped")
    return
end
local started = os.time()
-- unique ids per run: the server keeps data for the key between runs
local TAG = tostring(started)
local L1, L2 = "live-1-" .. TAG, "live-2-" .. TAG
local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. message, 2) end
    count = count + 1
    print("PASS " .. message); io.stdout:flush()
end

local http = HTTP.new()
local clock = os.time()
local function tick() clock = clock + 2; return clock end
local function device(name, protocol)
    local d = { state = {}, library = {}, categories = {}, foreign = Sync.newForeign() }
    d.sync = Sync.new(http, { url = url, api_key = key, allow_http = true, protocol = protocol,
        state = d.state, device_name = name, now = tick, foreign = d.foreign })
    function d:run()
        local _, _, stats = self.sync:syncNow(self.library, self.categories)
        return stats
    end
    return d
end
local function entry(id, title, chapters, read)
    local e = { source = "mangadex", favorite = true, date_added = 1764000000,
        manga = { id = id, title = title, url = "https://mangadex.org/title/" .. id, status = "ongoing",
            author = "Author " .. title, genres = { "Action" } },
        categories = {}, chapters = {}, read = {}, bookmarks = {}, last_page = {} }
    for i, cid in ipairs(chapters) do
        e.chapters[i] = { id = cid, title = "Chapter " .. i, number = i, date_upload = 1760000000 + i }
    end
    for _, cid in ipairs(read or {}) do e.read[cid] = true end
    return e
end

-- 0. the fixture-like backup with fork extras is accepted by the Go decoder
local probe = Sync.new(http, { url = url, api_key = key, allow_http = true, state = {} })
local fixture = {
    backupCategories = { { name = "Live", order = 1, uid = "424242", version = 1, lastModifiedAt = clock } },
    backupSources = { { name = "MangaDex", sourceId = "2499283573021220255" },
                      { name = "Far Ext", sourceId = "9223372036854775807" } },
    backupManga = {
        { source = "2499283573021220255", url = "/manga/live-0", title = "Live Zero", favorite = true,
          version = 1, lastModifiedAt = clock, categories = { 1 },
          chapters = { { url = "/chapter/z1", name = "Z1", read = true, lastPageRead = 3, chapterNumber = 1.5,
              version = 1, lastModifiedAt = clock } },
          history = { { url = "/chapter/z1", lastRead = clock * 1000, readDuration = 1000 } },
          tracking = { { syncId = 2, libraryId = 0, mediaId = 30013, status = 1, score = 85, lastChapterRead = 1 } },
          [Backup.PB.UNKNOWN] = { Backup.PB.encode_record(800, "string", "Custom SY title") } },
        { source = "9223372036854775807", url = "/far/1", title = "Far", favorite = true, version = 2,
          lastModifiedAt = clock, chapters = { { url = "/far/c1", name = "F1", read = true, version = 1, lastModifiedAt = clock } } },
    },
}
local ok, etag = probe:push(fixture, "")
check(ok and etag and etag ~= "", "v1 PUT accepted by SyncYomi, ETag " .. tostring(etag))
local nm, st = probe:pull()
check(nm == nil and st == etag, "If-None-Match with our ETag -> 304 not modified")
probe.state.etag = ""
local back, etag2 = probe:pull()
check(back and etag2 == etag and #back.backupManga == 2, "v1 GET returns the upload with same ETag")
local z
for _, bm in ipairs(back.backupManga) do if bm.url == "/manga/live-0" then z = bm end end
check(z and z.chapters[1].read and z.chapters[1].lastPageRead == 3 and z.chapters[1].chapterNumber == 1.5
    and z.history[1].readDuration == 1000 and z.tracking[1].mediaId == 30013, "server echo decodes field-exact")
local refused, why = probe:push(fixture, "uuid=stale")
check(not refused and why == "conflict", "stale If-Match -> 412 conflict")

-- 1. v2 snapshot render: the Go server re-encodes our data from its item store
check(probe:supportsV2(), "server advertises protocol v2")
local res = probe:_request("GET", "/api/sync/v2/snapshot", nil, { ["X-Sync-Cursor"] = "0" }, { 200, 304, 404 })
if res.code == 200 then
    local snap = Backup.decode(res.body)
    local titles = {}
    for _, bm in ipairs(snap.backupManga) do titles[bm.title] = bm end
    check(titles["Live Zero"] and titles["Live Zero"].chapters[1].read and titles["Far"],
        "server-rendered snapshot (Go protobuf) decodes with our reader")
    check(#snap.backupCategories >= 1 and snap.backupCategories[1].name == "Live", "server category render")
else
    print("snapshot returned " .. res.code .. " (legacy blob not imported yet)")
end

-- 2. v1 devices exchange data through the server
local A = device("Live A", "v1")
A.categories = { "Live", "Other" }
A.library["mangadex:" .. L1] = entry(L1, "Live One", { "l1", "l2", "l3" }, { "l1" })
A.library["mangadex:" .. L1].categories = { "Live" }
local sa = A:run()
check(sa.protocol == "v1" and sa.pushed, "device A v1 sync")
check(A.library["mangadex:live-0"] and A.library["mangadex:live-0"].read.z1, "A pulled the fixture manga")
check(A.foreign.manga["9223372036854775807|/far/1"], "unmapped extension manga kept aside")

local B = device("Live B", "v1")
B:run()
check(B.library["mangadex:" .. L1] and B.library["mangadex:" .. L1].read.l1, "B received A's library")
B.library["mangadex:" .. L1].read.l2 = true
B.library["mangadex:" .. L1].last_page.l3 = 9
B:run()
A:run()
check(A.library["mangadex:" .. L1].read.l2 and A.library["mangadex:" .. L1].last_page.l3 == 9,
    "A received B's progress via v1")

-- 3. a v2 device merges server-side
local C = device("Live C", "v2")
local sc = C:run()
check(sc.protocol == "v2" and C.state.cursor > 0, "v2 full merge, cursor " .. tostring(C.state.cursor))
check(C.library["mangadex:" .. L1] and C.library["mangadex:" .. L1].read.l2, "v2 device got the library")
C.library["mangadex:" .. L1].read.l3 = true
C.library["mangadex:" .. L2] = entry(L2, "Live Two", { "m1" }, { "m1" })
local sc2 = C:run()
check(sc2.uploaded == 2, "v2 delta uploads only changed manga (" .. tostring(sc2.uploaded) .. ")")
A:run()
check(A.library["mangadex:" .. L1].read.l3 and A.library["mangadex:" .. L2], "v1 device sees v2 device's changes")
local farkept
local final = Sync.new(http, { url = url, api_key = key, allow_http = true, state = {} }):pull()
for _, bm in ipairs(final.backupManga) do if bm.url == "/far/1" then farkept = bm end end
check(farkept and farkept.chapters[1].read, "foreign manga still on the server")

-- 4. two v2 devices: un-read and un-favourite propagate (versions, not OR)
local D = device("Live D", "auto")
local sd = D:run()
check(sd.protocol == "v2" and D.library["mangadex:" .. L1].read.l3, "auto protocol picks v2")
C.library["mangadex:" .. L1].read.l1 = nil
C.library["mangadex:" .. L2].favorite = false
C:run()
D:run()
check(not D.library["mangadex:" .. L1].read.l1, "un-read propagates between v2 devices")
check(D.library["mangadex:" .. L2].favorite == false, "un-favourite propagates between v2 devices")

-- 5. a larger library round trip
local E = device("Live E", "v2")
for i = 1, 300 do
    local ids = {}
    for j = 1, 60 do ids[j] = string.format("big-%s-%d-%d", TAG, i, j) end
    E.library["mangadex:big-" .. TAG .. "-" .. i] = entry("big-" .. TAG .. "-" .. i, "Big " .. i, ids, { ids[1], ids[2] })
end
local t0 = os.time()
local se = E:run()
local F = device("Live F", "v2")
F:run()
local n = 0
for k, e in pairs(F.library) do if k:find("^mangadex:big%-" .. TAG .. "%-") and e.read[k:sub(10) .. "-1"] then n = n + 1 end end
check(se.uploaded >= 300 and n == 300, string.format("300 manga x 60 chapters via v2 in %ds", os.time() - t0))
print(string.format("sync_live: %d checks passed in %ds", count, os.time() - started))
