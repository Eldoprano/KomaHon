-- SyncYomi client (the sync server used by TachiyomiSY / Komikku / Suwayomi)
-- plus TachiyomiSY's library merge rules, on top of our library model.
--
--   local sync = Sync.new(http, { url = "https://sync.example", api_key = "...",
--                                 allow_http = false, state = persisted_table })
--   sync:pull()                    --> backup|nil, etag, status ("ok"|"not_modified"|"missing")
--   sync:push(backup [, etag])     --> true, etag | false, "conflict"
--   sync:syncNow(library, categories) --> library, categories, stats
--   Sync.merge(local, remote_backup, opts) --> merged backup (SY mergeSyncData)
--   Sync.apply(library, categories, backup, state) --> stats (SY sync restore)
--
-- Protocol (SyncYomi server, internal/http/sync.go + syncv2.go; client side
-- TachiyomiSY data/sync/service/SyncYomiSyncService.kt):
--   v1  GET  /api/sync/content   If-None-Match: <etag>   -> 200 + ETag | 304 | 404
--       PUT  /api/sync/content   If-Match: <etag>, Content-Encoding: gzip,
--                                application/octet-stream -> 200 + ETag | 412
--   v2  GET  /api/sync/v2/capabilities -> 200 (v2) | 404 (old server, use v1)
--       POST /api/sync/v2/merge  X-Sync-Cursor, X-Sync-Full, X-Sync-Deleted-Categories
--                                -> backup + X-Sync-Cursor, X-Sync-Changed, X-Sync-Full-Requested
--   all requests: X-API-Token, X-Device-ID, X-Device-Name
--   POST /api/sync/event {"event":"SYNC_STARTED|SYNC_SUCCESS|SYNC_FAILED|SYNC_ERROR", ...}
--
-- Sync bookkeeping (version / lastModifiedAt, like SY's SQL triggers) lives in
-- entry.mihon.{version,last_modified_at,fp} and entry.mihon.chapter_meta[id];
-- everything else (etag, cursor, last sync time, device id, category uids) in
-- `state`, which the caller must persist (e.g. settings key "sync_state").
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Backup = dofile(HERE .. "backup.lua")
local Gzip = Backup.Gzip
local PB = Backup.PB

local Sync = {}
Sync.__index = Sync
Sync.Backup = Backup
Sync.FULL_SYNC_INTERVAL = 24 * 3600
Sync.MAX_BYTES = 64 * 1024 * 1024

local function log(fmt, ...)
    io.stdout:write("[mangalibrary sync] " .. string.format(fmt, ...) .. "\n")
    io.stdout:flush()
end

-- Progress for the UI: the sync runs in a child process, so the current
-- step goes to a small file the parent polls (Sync.progress_path).
local function step(text)
    log("step: %s", text)
    if not Sync.progress_path then return end
    local f = io.open(Sync.progress_path .. ".part", "w")
    if f then
        f:write(text)
        f:close()
        os.rename(Sync.progress_path .. ".part", Sync.progress_path)
    end
end
Sync.step = step

local function json_encode(value)
    local ok, json = pcall(require, "dkjson")
    if ok then return json.encode(value) end
    ok, json = pcall(require, "json")
    assert(ok, "No JSON encoder available")
    return json.encode(value)
end

local random_seeded = false
local function uuid4()
    if not random_seeded then
        math.randomseed(os.time() + math.floor((os.clock() * 1e6) % 1e6))
        random_seeded = true
    end
    local t = {}
    for i = 1, 16 do t[i] = math.random(0, 255) end
    t[7] = t[7] % 16 + 0x40
    t[9] = t[9] % 64 + 0x80
    local h = {}
    for i = 1, 16 do h[i] = string.format("%02x", t[i]) end
    local s = table.concat(h)
    return s:sub(1, 8) .. "-" .. s:sub(9, 12) .. "-" .. s:sub(13, 16) .. "-" .. s:sub(17, 20) .. "-" .. s:sub(21)
end
Sync.uuid4 = uuid4

local function random_uid()
    -- category uid: positive, below 2^53 so it stays an exact Lua number
    if not random_seeded then uuid4() end
    return string.format("%.0f", math.random(1, 2 ^ 26) * 2 ^ 26 + math.random(0, 2 ^ 26 - 1))
end

-- ------------------------------------------------------------- construction
function Sync.new(http, opts)
    opts = opts or {}
    assert(http, "Sync.new needs an http client")
    local url = tostring(opts.url or ""):gsub("%s+$", ""):gsub("/+$", "")
    local scheme = url:match("^(%a+)://[^/]")
    assert(scheme == "https" or (scheme == "http" and opts.allow_http),
        "SyncYomi URL must be https:// (enable allow_http for a LAN server)")
    assert(opts.api_key and opts.api_key ~= "", "SyncYomi API key missing")
    local self = setmetatable({
        http = http, url = url, api_key = opts.api_key, allow_http = opts.allow_http and true or false,
        protocol = opts.protocol or "auto",
        state = opts.state or {},
        device_name = opts.device_name or "Kobo (KOReader)",
        resolve_source = opts.resolve_source,
        suwayomi_fallback = opts.suwayomi_fallback,
        now = opts.now or os.time,
        all_entries = opts.all_entries,
        foreign_path = opts.foreign_path,
        foreign = opts.foreign,
    }, Sync)
    if not self.foreign then
        self.foreign = self.foreign_path and Sync.loadForeign(self.foreign_path) or Sync.newForeign()
    end
    local st = self.state
    st.device_id = st.device_id or opts.device_id or uuid4()
    st.etag = st.etag or ""
    st.last_sync_ms = st.last_sync_ms or 0
    st.cursor = st.cursor or 0
    st.last_pushed_at = st.last_pushed_at or 0
    st.last_full = st.last_full or 0
    st.category_meta = st.category_meta or {}
    st.pending_deleted_categories = st.pending_deleted_categories or {}
    return self
end

function Sync:headers(extra)
    local h = {
        ["X-API-Token"] = self.api_key,
        ["X-Device-ID"] = self.state.device_id,
        ["X-Device-Name"] = self.device_name,
    }
    for k, v in pairs(extra or {}) do h[k] = v end
    return h
end

function Sync:_request(method, path, body, headers, ok_codes)
    local res = self.http:request({
        url = self.url .. path, method = method, headers = self:headers(headers), body = body,
        allow_http = self.allow_http, ok_codes = ok_codes or { 200 }, full = true,
        max_bytes = Sync.MAX_BYTES,
    })
    local h = {}
    for k, v in pairs(res.headers or {}) do h[tostring(k):lower()] = v end
    res.headers = h
    return res
end

local function decode_body(body)
    if not body or body == "" then return { backupManga = {} } end
    return Backup.decode(body)
end

-- --------------------------------------------------------------- protocol v1
--- Download the stored backup. Returns backup|nil, etag, status.
function Sync:pull()
    local extra = {}
    if self.state.etag ~= "" then extra["If-None-Match"] = self.state.etag end
    local res = self:_request("GET", "/api/sync/content", nil, extra, { 200, 304, 404 })
    if res.code == 304 then return nil, self.state.etag, "not_modified" end
    if res.code == 404 then return nil, "", "missing" end
    local etag = res.headers.etag
    assert(etag and etag ~= "", "SyncYomi response has no ETag")
    local ok, backup = pcall(decode_body, res.body)
    if not ok then
        -- TachiyomiSY overwrites unreadable remote data with its own. Here
        -- that could replace a phone's whole library with this device's
        -- smaller one, so stop instead and leave the server untouched.
        error("The SyncYomi data could not be read (" .. tostring(backup)
            .. "). Nothing was uploaded; please report this.", 0)
    end
    return backup, etag, "ok"
end

--- Upload a backup (gzip protobuf). With an etag the server refuses (412)
-- when another device uploaded in between.
function Sync:push(backup, etag)
    if etag == nil then etag = self.state.etag end
    if #(backup.backupManga or {}) == 0 and #(backup.backupCategories or {}) == 0 then
        error("Refusing to upload an empty library", 0)
    end
    -- Plain protobuf, like the Android clients: SyncYomi stores the body as
    -- sent and hands it back unchanged, and a user's real server held raw
    -- protobuf from the phone. A gzip upload could not be read back by a
    -- client that decodes the bytes directly. (Pulls accept both.)
    local body = Backup.encode(backup)
    local extra = { ["Content-Type"] = "application/octet-stream" }
    if etag and etag ~= "" then extra["If-Match"] = etag end
    local res = self:_request("PUT", "/api/sync/content", body, extra, { 200, 412 })
    if res.code == 412 then return false, "conflict" end
    local new = res.headers.etag
    assert(new and new ~= "", "SyncYomi upload response has no ETag")
    self.state.etag = new
    return true, new
end

-- --------------------------------------------------------------- protocol v2
function Sync:supportsV2()
    if self.protocol == "v1" then return false end
    if self.protocol == "v2" then return true end
    if self.state.v2_host == self.url and self.state.v2 ~= nil then return self.state.v2 end
    local res = self:_request("GET", "/api/sync/v2/capabilities", nil, nil, { 200, 404 })
    local v2 = res.code == 200
    self.state.v2_host, self.state.v2 = self.url, v2
    return v2
end

--- Server-side merge. Returns remote backup, cursor, changed, full_requested.
function Sync:mergeV2(backup, full, deleted_category_uids)
    local extra = {
        ["X-Sync-Cursor"] = PB.int64_string(self.state.cursor or 0),
        ["X-Sync-Full"] = full and "true" or "false",
        ["Content-Encoding"] = "gzip",
        ["Content-Type"] = "application/octet-stream",
    }
    if deleted_category_uids and #deleted_category_uids > 0 then
        extra["X-Sync-Deleted-Categories"] = table.concat(deleted_category_uids, ",")
    end
    local body = Gzip.deflate(Backup.encode(backup))
    local res = self:_request("POST", "/api/sync/v2/merge", body, extra, { 200 })
    local cursor = tonumber(res.headers["x-sync-cursor"])
    assert(cursor, "SyncYomi merge response has no X-Sync-Cursor")
    local changed = res.headers["x-sync-changed"]
    changed = not (changed and changed:lower() == "false")
    local full_req = (res.headers["x-sync-full-requested"] or ""):lower() == "true"
    return decode_body(res.body), cursor, changed, full_req
end

function Sync:reportEvent(event, message)
    local ok, err = pcall(function()
        self:_request("POST", "/api/sync/event", json_encode({
            event = event, device_id = self.state.device_id,
            device_name = self.device_name, message = message,
        }), { ["Content-Type"] = "application/json; charset=utf-8" }, { 200, 201, 204 })
    end)
    if not ok then log("event %s not reported: %s", event, tostring(err)) end
end

-- ------------------------------------------------- foreign (unmapped) manga
-- Manga from Mihon sources we cannot open (no adapter, no Suwayomi mapping)
-- are kept verbatim and re-uploaded, so a v1 sync never drops another
-- device's entries. Stored as a gzip protobuf sidecar, not in settings.
function Sync.newForeign() return { manga = {}, names = {} } end

function Sync.loadForeign(path)
    local f = Sync.newForeign()
    local fh = path and io.open(path, "rb")
    if not fh then return f end
    fh:close()
    local ok, b = pcall(Backup.read, path)
    if not ok then log("ignoring unreadable %s: %s", path, tostring(b)); return f end
    for _, s in ipairs(b.backupSources or {}) do f.names[s.sourceId] = s.name end
    for _, bm in ipairs(b.backupManga or {}) do f.manga[tostring(bm.source) .. "|" .. tostring(bm.url)] = bm end
    return f
end

function Sync.saveForeign(path, foreign)
    if not path then return end
    local b = { backupManga = {}, backupSources = {} }
    local keys = {}
    for k in pairs(foreign.manga) do keys[#keys + 1] = k end
    table.sort(keys)
    local seen = {}
    for _, k in ipairs(keys) do
        local bm = foreign.manga[k]
        b.backupManga[#b.backupManga + 1] = bm
        if not seen[bm.source] then
            seen[bm.source] = true
            b.backupSources[#b.backupSources + 1] = { sourceId = bm.source, name = foreign.names[bm.source] or "" }
        end
    end
    if #keys == 0 then os.remove(path); return end
    Backup.write(path, b)
end

local function foreign_list(foreign)
    local keys, list = {}, {}
    for k in pairs((foreign and foreign.manga) or {}) do keys[#keys + 1] = k end
    table.sort(keys)
    for i, k in ipairs(keys) do list[i] = foreign.manga[k] end
    return list
end

-- ------------------------------------------------------- version bookkeeping
local function sorted_copy(list)
    local out = {}
    for i, v in ipairs(list or {}) do out[i] = tostring(v) end
    table.sort(out)
    return out
end

-- Fields SY's update_manga_version trigger watches (+ category membership).
local function manga_fp(entry)
    local m = entry.manga or {}
    return table.concat({ entry.favorite and "1" or "0", m.description or "",
        (entry.mihon and entry.mihon.url) or m.url or "",
        table.concat(sorted_copy(entry.categories), "\31") }, "\30")
end
-- Fields SY's update_chapter_version trigger watches.
local function chapter_fp(entry, cid)
    return ((entry.read and entry.read[cid]) and "r" or "-")
        .. ((entry.bookmarks and entry.bookmarks[cid]) and "b" or "-")
        .. tostring(tonumber(entry.last_page and entry.last_page[cid]) or 0)
end
Sync.manga_fp, Sync.chapter_fp = manga_fp, chapter_fp

local function chapter_ids(entry)
    local ids, seen = {}, {}
    local function add(id)
        id = tostring(id)
        if not seen[id] then seen[id] = true; ids[#ids + 1] = id end
    end
    for _, c in ipairs(entry.chapters or {}) do if c.id ~= nil then add(c.id) end end
    for _, t in ipairs({ entry.read or {}, entry.bookmarks or {}, entry.last_page or {} }) do
        for id, v in pairs(t) do if v then add(id) end end
    end
    for id in pairs((entry.mihon and entry.mihon.chapter_meta) or {}) do add(id) end
    return ids
end

-- Which manga this device holds (count + order-independent checksum of the
-- keys): a manga removed here changes no field, only this.
function Sync.keySig(library)
    local n, sum = 0, 0
    for key in pairs(library or {}) do
        n = n + 1
        local h = 5381
        for i = 1, #key do h = (h * 33 + key:byte(i)) % 2147483647 end
        sum = (sum + h) % 2147483647
    end
    return n .. ":" .. sum
end

--- Bump version/lastModifiedAt of every manga, chapter and category whose
-- tracked fields changed since the last stamp (what SY's triggers do on write).
function Sync.stamp(library, categories, state, now)
    now = now or os.time()
    local bumped = { manga = 0, chapters = 0, categories = 0 }
    for _, entry in pairs(library or {}) do
        entry.mihon = entry.mihon or {}
        local m = entry.mihon
        m.chapter_meta = m.chapter_meta or {}
        local fp = manga_fp(entry)
        if (m.version or 0) == 0 then
            m.version, m.last_modified_at, m.fp = 1, now, fp
            bumped.manga = bumped.manga + 1
        elseif m.fp ~= fp then
            m.version, m.last_modified_at, m.fp = m.version + 1, now, fp
            bumped.manga = bumped.manga + 1
        end
        for _, cid in ipairs(chapter_ids(entry)) do
            local cfp = chapter_fp(entry, cid)
            local meta = m.chapter_meta[cid]
            if meta and meta.fp == nil then meta.fp = "?" end
            if not meta and cfp ~= "--0" then
                meta = { version = 0, fp = "--0" }
                m.chapter_meta[cid] = meta
            end
            if meta and meta.fp ~= cfp then
                meta.version = (meta.version or 0) + 1
                meta.last_modified_at = now
                meta.fp = cfp
                bumped.chapters = bumped.chapters + 1
            end
        end
    end
    -- categories: uid + version per name; deleted names become pending tombstones
    if state then
        local cm = state.category_meta or {}
        state.category_meta = cm
        local present = {}
        for i, name in ipairs(categories or {}) do
            if name ~= "Default" then
                present[name] = true
                local meta = cm[name]
                local cfp = tostring(i)
                if not meta then
                    meta = { uid = random_uid(), version = 1, last_modified_at = now, order = i, fp = cfp }
                    cm[name] = meta
                    bumped.categories = bumped.categories + 1
                else
                    meta.uid = meta.uid or random_uid()
                    if meta.fp ~= cfp then
                        meta.version = (meta.version or 0) + 1
                        meta.last_modified_at, meta.order, meta.fp = now, i, cfp
                        bumped.categories = bumped.categories + 1
                    end
                end
            end
        end
        for name, meta in pairs(cm) do
            if not present[name] then
                if meta.uid then
                    table.insert(state.pending_deleted_categories, meta.uid)
                end
                cm[name] = nil
            end
        end
    end
    return bumped
end

local function manga_key(bm) return tostring(bm.source) .. "|" .. tostring(bm.url) end

--- The manga a backup holds, as a set of "<source id>|<url>" keys.
function Sync.mangaKeys(backup)
    local keys = {}
    for _, bm in ipairs((backup and backup.backupManga) or {}) do keys[manga_key(bm)] = true end
    return keys
end

--- Local library -> Backup with sync metadata. `since` (seconds) builds a v2
-- delta: only manga/chapters stamped after it (stamps use the sync start time).
-- opts.known (Sync.mangaKeys of the server's data): a manga the server holds
-- and this library holds too always goes along, whatever its state. The
-- merge reads a manga missing from our side as removed here, which is only
-- true of one the library no longer has. (A phone uploads manga outside its
-- library that were merely opened; restored from its backup they are here
-- with no read chapter.)
function Sync.buildBackup(library, categories, state, opts)
    opts = opts or {}
    local known = opts.known
    local cat_meta = {}
    for name, m in pairs((state and state.category_meta) or {}) do
        cat_meta[name] = { order = m.order, uid = m.uid, version = m.version,
            last_modified_at = m.last_modified_at, flags = m.flags, id = m.id }
    end
    local since = opts.since
    local chosen = {}
    local function include(entry, key)
        local wanted = opts.all or entry.favorite or (entry.mihon and entry.mihon.synced) or false
        if not wanted then
            for _, v in pairs(entry.read or {}) do if v then wanted = true; break end end
        end
        if not wanted and known then
            local bm = Backup.mangaFromEntry(key, entry, {})
            wanted = bm ~= nil and known[manga_key(bm)] == true
        end
        if wanted then chosen[entry] = true end
        return wanted
    end
    local backup = Backup.fromLibrary(library, categories, {
        category_meta = cat_meta, include = include,
        -- v1 re-uploads the settings sections it last saw; v2 sends them only when
        -- changed (client copy wins there), and we never change them
        root_unknown_hex = (not opts.no_settings) and state and state.root_unknown_hex or nil,
        -- a delta only carries what we changed; foreign entries never change here
        extra_manga = (not since) and foreign_list(opts.foreign) or nil,
        extra_source_names = opts.foreign and opts.foreign.names,
    })
    -- once uploaded, an entry keeps travelling (so un-favouriting propagates)
    for entry in pairs(chosen) do
        if entry.mihon then entry.mihon.synced = true end
    end
    -- Two library entries can be the same manga to Mihon (one kept under a
    -- removed source and one under its extension, or two id spellings of a
    -- removed source). One goes up: the one in the library, then the one
    -- with the higher version, so a leftover copy never un-favourites it.
    local at, unique = {}, {}
    for _, bm in ipairs(backup.backupManga) do
        local k = manga_key(bm)
        local i = at[k]
        if not i then
            unique[#unique + 1] = bm
            at[k] = #unique
        else
            local old = unique[i]
            local fav, old_fav = bm.favorite ~= false, old.favorite ~= false
            if (fav and not old_fav) or (fav == old_fav and (bm.version or 0) >= (old.version or 0)) then
                unique[i] = bm
            end
        end
    end
    backup.backupManga = unique
    if since then
        local kept = {}
        for _, bm in ipairs(backup.backupManga) do
            local changed_chapters = {}
            for _, c in ipairs(bm.chapters) do
                if (c.lastModifiedAt or 0) > since then changed_chapters[#changed_chapters + 1] = c end
            end
            if (bm.lastModifiedAt or 0) > since or #changed_chapters > 0 then
                bm.chapters = changed_chapters
                kept[#kept + 1] = bm
            end
        end
        backup.backupManga = kept
    end
    return backup
end

-- ------------------------------------------------------------- merge (v1)
local function by(list, keyfn)
    local map, order = {}, {}
    for _, item in ipairs(list or {}) do
        local k = keyfn(item)
        if map[k] == nil then order[#order + 1] = k end
        map[k] = item -- associateBy: last wins
    end
    return map, order
end

local function shallow(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

-- SyncService.mergeChapters
local function merge_chapters(local_list, remote_list, last_sync)
    local lmap, lorder = by(local_list, function(c) return c.url end)
    local rmap, rorder = by(remote_list, function(c) return c.url end)
    local keys, seen = {}, {}
    for _, k in ipairs(lorder) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    for _, k in ipairs(rorder) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    local out = {}
    for _, k in ipairs(keys) do
        local l, r = lmap[k], rmap[k]
        if l and not r then
            if last_sync == 0 or (l.lastModifiedAt or 0) > last_sync then out[#out + 1] = l end
        elseif r and not l then
            if last_sync == 0 or (r.lastModifiedAt or 0) > last_sync then out[#out + 1] = r end
        else
            if (l.version or 0) >= (r.version or 0) then
                if #(local_list or {}) < #(remote_list or {}) then
                    l = shallow(l); l.sourceOrder = r.sourceOrder
                end
                out[#out + 1] = l
            else
                out[#out + 1] = r
            end
        end
    end
    return out
end

-- SyncService.mergeCategoriesLists (lastSyncMs in milliseconds)
local function merge_categories(local_list, remote_list, last_sync_ms)
    if not local_list then return remote_list or {} end
    if not remote_list then return local_list end
    local result, processed = {}, {}
    local by_uid, by_name = {}, {}
    for _, c in ipairs(local_list) do
        if c.uid and c.uid ~= "0" then by_uid[c.uid] = c end
        by_name[c.name] = c
    end
    for _, remote in ipairs(remote_list) do
        local match
        if remote.uid and remote.uid ~= "0" then match = by_uid[remote.uid] end
        if not match then match = by_name[remote.name] end
        if match then
            processed[match] = true
            -- A device's first sync adopts the server's categories: our
            -- copy was only just stamped (version 1, order by position) and
            -- must not replace Mihon's order, id and sort flags.
            if last_sync_ms ~= 0 and (match.version or 0) >= (remote.version or 0) then
                if match.id == nil or match.flags == nil then
                    match = shallow(match)
                    if match.id == nil then match.id = remote.id end
                    if match.flags == nil then match.flags = remote.flags end
                end
                result[#result + 1] = match
            else
                local r = remote
                if not r.uid or r.uid == "0" then r = shallow(remote); r.uid = match.uid end
                result[#result + 1] = r
            end
        elseif last_sync_ms == 0 or (remote.lastModifiedAt or 0) * 1000 > last_sync_ms then
            result[#result + 1] = remote
        end
    end
    for _, l in ipairs(local_list) do
        if not processed[l] and (last_sync_ms == 0 or (l.lastModifiedAt or 0) * 1000 > last_sync_ms) then
            result[#result + 1] = l
        end
    end
    -- stable sort by order (Kotlin sortedBy is stable)
    for i, c in ipairs(result) do c._i = i end
    table.sort(result, function(a, b)
        if (a.order or 0) ~= (b.order or 0) then return (a.order or 0) < (b.order or 0) end
        return a._i < b._i
    end)
    for _, c in ipairs(result) do c._i = nil end
    return result
end

--- TachiyomiSY SyncService.mergeSyncData on two Backup tables.
-- `local_side` may also be { library=, categories=, state= } (converted first).
-- opts.last_sync_ms: SY lastSyncTimestamp (0 = first sync, keep everything).
function Sync.merge(local_side, remote, opts)
    opts = opts or {}
    local localb = local_side
    if local_side and local_side.backupManga == nil then
        local lib = local_side.library or local_side
        localb = Sync.buildBackup(lib, local_side.categories or opts.categories or {},
            local_side.state or opts.state)
    end
    remote = remote or { backupManga = {} }
    local last_sync_ms = opts.last_sync_ms or 0
    local last_sync = math.floor(last_sync_ms / 1000)

    local merged_cats = merge_categories(localb.backupCategories or {}, remote.backupCategories or {}, last_sync_ms)
    local lcat = by(localb.backupCategories, function(c) return c.order or 0 end)
    local rcat = by(remote.backupCategories, function(c) return c.order or 0 end)
    local mcat_by_name = by(merged_cats, function(c) return c.name end)
    local function update_categories(manga, map)
        local out = {}
        for _, order in ipairs(manga.categories or {}) do
            local c = map[order]
            local mc = c and mcat_by_name[c.name]
            if mc then out[#out + 1] = mc.order or 0 end
        end
        manga = shallow(manga)
        manga.categories = out
        return manga
    end

    local key = manga_key
    local lmap, lorder = by(localb.backupManga, key)
    local rmap, rorder = by(remote.backupManga, key)
    local keys, seen = {}, {}
    for _, k in ipairs(lorder) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    for _, k in ipairs(rorder) do if not seen[k] then seen[k] = true; keys[#keys + 1] = k end end
    local merged_manga, stats = {}, { from_local = 0, from_remote = 0, dropped = 0 }
    for _, k in ipairs(keys) do
        local l, r = lmap[k], rmap[k]
        if l and not r then
            if last_sync == 0 or (l.lastModifiedAt or 0) > last_sync then
                merged_manga[#merged_manga + 1] = update_categories(l, lcat)
                stats.from_local = stats.from_local + 1
            else
                stats.dropped = stats.dropped + 1
            end
        elseif r and not l then
            if last_sync == 0 or (r.lastModifiedAt or 0) > last_sync then
                merged_manga[#merged_manga + 1] = update_categories(r, rcat)
                stats.from_remote = stats.from_remote + 1
            else
                stats.dropped = stats.dropped + 1
            end
        else
            local chapters = merge_chapters(l.chapters, r.chapters, last_sync)
            local pick, map
            if (l.version or 0) >= (r.version or 0) then
                pick, map = l, lcat
                stats.from_local = stats.from_local + 1
            else
                pick, map = r, rcat
                stats.from_remote = stats.from_remote + 1
            end
            pick = update_categories(pick, map)
            pick.chapters = chapters
            merged_manga[#merged_manga + 1] = pick
        end
    end

    -- sources: union by id, local wins
    local srcmap, srcorder = {}, {}
    for _, list in ipairs({ localb.backupSources or {}, remote.backupSources or {} }) do
        for _, s in ipairs(list) do
            if not srcmap[s.sourceId] then
                srcmap[s.sourceId] = s
                srcorder[#srcorder + 1] = s.sourceId
            end
        end
    end
    local sources = {}
    for _, id in ipairs(srcorder) do sources[#sources + 1] = srcmap[id] end

    return {
        backupManga = merged_manga,
        backupCategories = merged_cats,
        backupSources = sources,
        -- preferences/extension repos: we do not edit them, keep the remote copy
        [PB.UNKNOWN] = remote[PB.UNKNOWN] or localb[PB.UNKNOWN],
    }, stats
end

-- ---------------------------------------------------------------- restore
local function ensure(entry)
    entry.read = entry.read or {}
    entry.bookmarks = entry.bookmarks or {}
    entry.last_page = entry.last_page or {}
    entry.chapters = entry.chapters or {}
    entry.trackers = entry.trackers or {}
    entry.mihon = entry.mihon or {}
    entry.mihon.chapter_meta = entry.mihon.chapter_meta or {}
    entry.mihon.history = entry.mihon.history or {}
end

local function refresh_fps(entry)
    entry.mihon.fp = manga_fp(entry)
    for _, cid in ipairs(chapter_ids(entry)) do
        local meta = entry.mihon.chapter_meta[cid]
        if meta then meta.fp = chapter_fp(entry, cid) end
    end
end

--- Apply a (merged or server-returned) backup to the local library with
-- SY's sync restore semantics: per manga/chapter the higher version wins and
-- its state replaces ours (so "unread" and "un-favourite" propagate); history
-- keeps the latest read; tracking keeps the higher progress.
-- opts.delete_missing_categories (default true): the backup's category list is complete.
function Sync.apply(library, categories, backup, state, opts)
    opts = opts or {}
    state = state or {}
    local conv = Backup.toLibrary(backup, {
        resolve_source = opts.resolve_source, suwayomi_fallback = opts.suwayomi_fallback,
    })
    local foreign = opts.foreign
    if foreign then
        for _, s in ipairs(backup.backupSources or {}) do
            if s.name and s.name ~= "" then foreign.names[s.sourceId] = s.name end
        end
        for _, bm in ipairs(conv.unresolved_manga) do
            foreign.manga[tostring(bm.source) .. "|" .. tostring(bm.url)] = bm
        end
    end
    local stats = { added = 0, updated = 0, kept_local = 0, chapters = 0, unresolved = conv.stats.skipped,
        categories_added = 0, categories_removed = 0, deleted = {} }

    -- categories
    if backup.backupCategories then
        local have = {}
        for _, c in ipairs(categories) do have[c] = true end
        local remote_names = {}
        for _, name in ipairs(conv.categories) do
            remote_names[name] = true
            if not have[name] then
                categories[#categories + 1] = name
                have[name] = true
                stats.categories_added = stats.categories_added + 1
            end
        end
        if opts.delete_missing_categories ~= false then
            for i = #categories, 1, -1 do
                local name = categories[i]
                if name ~= "Default" and not remote_names[name] then
                    table.remove(categories, i)
                    stats.categories_removed = stats.categories_removed + 1
                    for _, entry in pairs(library) do
                        for j = #(entry.categories or {}), 1, -1 do
                            if entry.categories[j] == name then table.remove(entry.categories, j) end
                        end
                    end
                    if state.category_meta then state.category_meta[name] = nil end
                end
            end
        end
        -- adopt the server's order for the names we have
        local order = {}
        for name, m in pairs(conv.category_meta) do order[name] = m.order or 0 end
        local idx = {}
        for i, name in ipairs(categories) do idx[name] = i end
        table.sort(categories, function(a, b)
            local oa, ob = order[a], order[b]
            if oa and ob and oa ~= ob then return oa < ob end
            if (oa ~= nil) ~= (ob ~= nil) then return oa ~= nil end
            return idx[a] < idx[b]
        end)
        state.category_meta = state.category_meta or {}
        for i, name in ipairs(categories) do
            local m = conv.category_meta[name]
            if m then
                state.category_meta[name] = { uid = m.uid or (state.category_meta[name] or {}).uid,
                    version = m.version or 0, last_modified_at = m.last_modified_at,
                    order = m.order ~= nil and m.order or i, fp = tostring(i), flags = m.flags, id = m.id }
            end
        end
    end
    if backup[PB.UNKNOWN] and opts.keep_settings ~= false then
        local hexed = {}
        for i, raw in ipairs(backup[PB.UNKNOWN]) do hexed[i] = Backup.hex(raw) end
        state.root_unknown_hex = hexed
    end

    for key, remote in pairs(conv.library) do
        local cur = library[key]
        local rm = remote.mihon
        if not cur then
            -- Non-library entries (removed from the library, but with reading
            -- history) are kept too, as Mihon keeps them: otherwise the next
            -- upload would drop them from the server.
            do
                ensure(remote)
                for _, rc in ipairs(remote.chapters) do
                    local cid = tostring(rc.id)
                    local meta = remote.mihon.chapter_meta[cid] or {}
                    meta.version = meta.version or 0
                    remote.mihon.chapter_meta[cid] = meta
                end
                remote.mihon.version = rm.version or 0
                remote.mihon.synced = true
                refresh_fps(remote)
                library[key] = remote
                stats.added = stats.added + 1
            end
        else
            ensure(cur)
            local cm = cur.mihon
            local keeps_local = (cm.version or 0) > (rm.version or 0)
            if keeps_local then
                stats.kept_local = stats.kept_local + 1
            else
                cur.favorite = remote.favorite
                if #remote.categories > 0 then cur.categories = remote.categories end
                local lm, rmanga = cur.manga or {}, remote.manga
                cur.manga = lm
                for _, f in ipairs({ "title", "author", "artist", "description", "cover_url", "status" }) do
                    if lm[f] == nil or lm[f] == "" then lm[f] = rmanga[f] end
                end
                if not lm.genres or #lm.genres == 0 then lm.genres = rmanga.genres end
                if remote.date_added and (not cur.date_added or remote.date_added < cur.date_added) then
                    cur.date_added = remote.date_added
                end
                if remote.viewer then cur.viewer = remote.viewer end
                cm.version, cm.last_modified_at = rm.version or 0, rm.last_modified_at
                cm.source_id = cm.source_id or rm.source_id
                cm.source_name = cm.source_name or rm.source_name
                cm.url = cm.url or rm.url
                for _, f in ipairs({ "viewer_flags", "chapter_flags", "notes", "excluded_scanlators",
                    "update_strategy" }) do
                    if rm[f] ~= nil then cm[f] = rm[f] end
                end
                stats.updated = stats.updated + 1
            end
            -- chapters (always, version per chapter)
            local known = {}
            for _, c in ipairs(cur.chapters) do known[tostring(c.id)] = true end
            for _, rc in ipairs(remote.chapters) do
                local cid = tostring(rc.id)
                local rmeta = rm.chapter_meta[cid] or {}
                local lmeta = cm.chapter_meta[cid]
                if not (lmeta and (lmeta.version or 0) > (rmeta.version or 0)) then
                    cur.read[cid] = remote.read[cid] or nil
                    cur.bookmarks[cid] = remote.bookmarks[cid] or nil
                    cur.last_page[cid] = remote.last_page[cid]
                    if cur.read_manual then cur.read_manual[cid] = nil end
                    lmeta = lmeta or {}
                    for k, v in pairs(rmeta) do lmeta[k] = v end
                    lmeta.version = rmeta.version or 0
                    cm.chapter_meta[cid] = lmeta
                    stats.chapters = stats.chapters + 1
                end
                if not known[cid] then
                    cur.chapters[#cur.chapters + 1] = rc
                    known[cid] = true
                end
            end
            -- history: later read wins per chapter
            for cid, h in pairs(rm.history) do
                local lh = cm.history[cid]
                if not lh or (h.last_read or 0) > (lh.last_read or 0) then cm.history[cid] = h end
            end
            if remote.history and (not cur.history or (cur.history.time or 0) < remote.history.time) then
                cur.history = remote.history
            end
            -- tracking: new trackers added, existing only move forward
            for name, t in pairs(remote.trackers) do
                local lt = cur.trackers[name]
                if not lt then
                    cur.trackers[name] = t
                elseif (tonumber(t.progress) or 0) > (tonumber(lt.progress) or 0) then
                    lt.progress = t.progress
                end
            end
            refresh_fps(cur)
        end
    end

    -- v2 tombstones for whole manga
    for _, d in ipairs(backup.deletions or {}) do
        if d.kind == "manga" and d.key then
            if foreign and foreign.manga[d.key] then
                foreign.manga[d.key] = nil
                stats.deleted[#stats.deleted + 1] = d.key
            end
            local sid, url = d.key:match("^(%-?%d+)|(.*)$")
            for key, entry in pairs(library) do
                local m = entry.mihon or {}
                if sid and m.source_id == sid and m.url == url
                    and (m.last_modified_at or 0) <= (d.at or 0) then
                    library[key] = nil
                    stats.deleted[#stats.deleted + 1] = key
                end
            end
        end
    end
    return stats
end

-- ---------------------------------------------------------------- one-shot
--- Pure local merge of a remote backup into the library (no network):
-- stamp, build local backup, SY merge, then restore the merged result.
function Sync.mergeLibrary(library, categories, remote, state, opts)
    opts = opts or {}
    state = state or {}
    Sync.stamp(library, categories, state, opts.now)
    local localb = Sync.buildBackup(library, categories, state,
        { all = opts.all, foreign = opts.foreign, known = Sync.mangaKeys(remote) })
    local merged, mstats = Sync.merge(localb, remote, { last_sync_ms = state.last_sync_ms or 0 })
    local astats = Sync.apply(library, categories, merged, state, opts)
    for k, v in pairs(mstats) do astats[k] = v end
    return library, categories, astats, merged
end

local function v1_round(self, library, categories, now)
    step("Downloading the library from the server")
    local remote, etag, status = self:pull()
    log("pulled remote data: %s (%d manga)", status, remote and #(remote.backupManga or {}) or 0)
    step("Preparing your library")
    local localb = Sync.buildBackup(library, categories, self.state,
        { all = self.all_entries, foreign = self.foreign, known = remote and Sync.mangaKeys(remote) or nil })
    local merged, mstats = localb, {}
    if remote then
        step(string.format("Merging %d manga from the server", #(remote.backupManga or {})))
        merged, mstats = Sync.merge(localb, remote, { last_sync_ms = self.state.last_sync_ms })
    end
    -- Safety net: an upload should never silently drop manga the server has.
    -- When the server says "not modified", compare with what it held last time.
    local remote_n = remote and #(remote.backupManga or {}) or (tonumber(self.state.server_manga) or 0)
    local merged_n = #(merged.backupManga or {})
    if remote_n > 0 and merged_n < remote_n and (remote_n - merged_n) > math.max(3, math.floor(remote_n * 0.05)) then
        error(string.format("Sync stopped: the upload would remove %d of %d manga from the server. Nothing was uploaded.",
            remote_n - merged_n, remote_n), 0)
    end
    local ok, result = true, etag
    -- The server answered "not modified" and nothing here changed since the
    -- last upload: the upload would be byte-for-byte what it already holds.
    -- (push_pending stays true until an upload succeeds, so changes are never
    -- skipped; an unknown state counts as pending.)
    if not remote and self.state.etag ~= "" and self.state.push_pending == false then
        log("v1: server unchanged and nothing changed here; no upload")
        self.state.server_manga = merged_n
        return true, etag, remote, merged, mstats, true
    end
    if #(merged.backupManga or {}) > 0 or #(merged.backupCategories or {}) > 0 then
        step(string.format("Uploading %d manga", merged_n))
        ok, result = self:push(merged, etag)
    end
    if ok then
        self.state.server_manga = merged_n
        self.state.push_pending = false
        self.state.pushed_sig = Sync.keySig(library)
    end
    return ok, result, remote, merged, mstats
end

--- Full synchronisation with the configured SyncYomi server.
-- Returns library, categories, stats; mutates both tables and self.state.
function Sync:syncNow(library, categories)
    library, categories = library or {}, categories or {}
    local started = self.now()
    step("Connecting to the server")
    self:reportEvent("SYNC_STARTED")
    local ok, result = pcall(function()
        local bumped = Sync.stamp(library, categories, self.state, started)
        if bumped.manga + bumped.chapters + bumped.categories > 0
            or #(self.state.pending_deleted_categories or {}) > 0 or self.state.push_pending == nil
            or self.state.pushed_sig ~= Sync.keySig(library) then
            self.state.push_pending = true
        end
        local stats = { protocol = "v1" }
        if self:supportsV2() then
            stats.protocol = "v2"
            local full = (self.state.cursor or 0) == 0 or self.state.full_requested
                or started - (self.state.last_full or 0) > Sync.FULL_SYNC_INTERVAL
            local localb = Sync.buildBackup(library, categories, self.state, {
                all = self.all_entries, since = (not full) and self.state.last_pushed_at or nil,
                foreign = self.foreign, no_settings = true })
            local pending = {}
            for i, uid in ipairs(self.state.pending_deleted_categories) do pending[i] = uid end
            log("v2 merge: %s upload, %d manga", full and "full" or "delta", #localb.backupManga)
            step(string.format("Exchanging %d manga with the server", #localb.backupManga))
            local remote, cursor, changed, full_req = self:mergeV2(localb, full, pending)
            self.state.cursor, self.state.full_requested = cursor, full_req
            if full then self.state.last_full = started end
            -- forget only the uids we sent
            local sent = {}
            for _, uid in ipairs(pending) do sent[uid] = true end
            local keep = {}
            for _, uid in ipairs(self.state.pending_deleted_categories) do
                if not sent[uid] then keep[#keep + 1] = uid end
            end
            self.state.pending_deleted_categories = keep
            stats.uploaded, stats.changed, stats.cursor = #localb.backupManga, changed, cursor
            if changed then
                local applied, a = pcall(Sync.apply, library, categories, remote, self.state, {
                    resolve_source = self.resolve_source, suwayomi_fallback = self.suwayomi_fallback,
                    foreign = self.foreign, keep_settings = false })
                if not applied then
                    -- the cursor moved past data we failed to apply: self-heal next time
                    self.state.full_requested = true
                    error(a, 0)
                end
                for k, v in pairs(a) do stats[k] = v end
            end
        else
            local pushed, info, remote, merged, mstats, skipped = v1_round(self, library, categories, started)
            if not pushed and info == "conflict" then
                log("upload conflict (412); another device synced, retrying once")
                pushed, info, remote, merged, mstats, skipped = v1_round(self, library, categories, started)
            end
            stats.skipped_upload = skipped or nil
            for k, v in pairs(mstats or {}) do stats[k] = v end
            stats.pushed, stats.etag = pushed, pushed and info or nil
            stats.uploaded = skipped and 0 or #(merged.backupManga or {})
            if remote then
                step("Updating the library on this device")
                local a = Sync.apply(library, categories, merged, self.state, {
                    resolve_source = self.resolve_source, suwayomi_fallback = self.suwayomi_fallback,
                    foreign = self.foreign })
                for k, v in pairs(a) do stats[k] = v end
            end
            if not pushed then error("Upload rejected: " .. tostring(info), 0) end
            -- v1 propagates category deletions by absence; no tombstones needed
            self.state.pending_deleted_categories = {}
        end
        Sync.saveForeign(self.foreign_path, self.foreign)
        self.state.last_sync_ms = started * 1000
        self.state.last_pushed_at = started
        return stats
    end)
    if not ok then
        self:reportEvent("SYNC_ERROR", tostring(result))
        error(result, 0)
    end
    self:reportEvent("SYNC_SUCCESS")
    log("sync done (%s): uploaded %s manga, %s updated, %s added", result.protocol,
        tostring(result.uploaded), tostring(result.updated or 0), tostring(result.added or 0))
    return library, categories, result
end

return Sync
