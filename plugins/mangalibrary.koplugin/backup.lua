-- Mihon / Tachiyomi backup (.tachibk = gzip(protobuf Backup)) import and export.
--
--   Backup.read(path)                    --> backup table (decoded protobuf)
--   Backup.decode(bytes) / Backup.encode(backup) --> raw (optionally gzipped) bytes
--   Backup.toLibrary(backup, opts)       --> { library=, categories=, category_meta=,
--                                             unknown_sources=, unresolved=, stats= }
--   Backup.fromLibrary(library, categories, opts) --> backup table
--   Backup.write(path, backup)           --> writes gzip(protobuf) atomically
--
-- Field numbers follow Mihon's app/.../data/backup/models/*.kt plus the
-- TachiyomiSY sync fields (manga 106/109, chapter 11/12, category 601-603)
-- that Mihon ignores. Unknown fields (fork extras, preferences, ...) are kept
-- raw so a read -> write round trip does not lose them.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local PB = dofile(HERE .. "protobuf.lua")
local Gzip = dofile(HERE .. "gzip.lua")

local Backup = {}
Backup.PB, Backup.Gzip = PB, Gzip

-- ------------------------------------------------------------------ schemas
local M = PB.message
local S = {}
S.BackupCategory = M("BackupCategory", {
    { 1, "name", "string", required = true },
    { 2, "order", "int64" },
    { 3, "id", "int64" },
    { 100, "flags", "int64" },
    { 601, "version", "int64" },        -- SY sync
    { 602, "uid", "int64s" },           -- SY sync (random 64-bit)
    { 603, "lastModifiedAt", "int64" }, -- SY sync, seconds
})
S.BackupChapter = M("BackupChapter", {
    { 1, "url", "string", required = true },
    { 2, "name", "string", required = true },
    { 3, "scanlator", "string" },
    { 4, "read", "bool" },
    { 5, "bookmark", "bool" },
    { 6, "lastPageRead", "int64" },
    { 7, "dateFetch", "int64" },
    { 8, "dateUpload", "int64" },
    { 9, "chapterNumber", "float" },
    { 10, "sourceOrder", "int64" },
    { 11, "lastModifiedAt", "int64" }, -- SY sync, seconds
    { 12, "version", "int64" },        -- SY sync
    { 13, "memo", "bytes" },
})
S.BackupHistory = M("BackupHistory", {
    { 1, "url", "string", required = true },
    { 2, "lastRead", "int64", required = true },
    { 3, "readDuration", "int64" },
})
S.BackupTracking = M("BackupTracking", {
    { 1, "syncId", "int32", required = true },
    { 2, "libraryId", "int64", required = true },
    { 3, "mediaIdInt", "int32" },
    { 4, "trackingUrl", "string" },
    { 5, "title", "string" },
    { 6, "lastChapterRead", "float" },
    { 7, "totalChapters", "int32" },
    { 8, "score", "float" },
    { 9, "status", "int32" },
    { 10, "startedReadingDate", "int64" },
    { 11, "finishedReadingDate", "int64" },
    { 12, "private", "bool" },
    { 100, "mediaId", "int64" },
})
S.BackupManga = M("BackupManga", {
    { 1, "source", "int64s", required = true },
    { 2, "url", "string", required = true },
    { 3, "title", "string" },
    { 4, "artist", "string" },
    { 5, "author", "string" },
    { 6, "description", "string" },
    { 7, "genre", "string", repeated = true },
    { 8, "status", "int32" },
    { 9, "thumbnailUrl", "string" },
    { 13, "dateAdded", "int64" },
    { 14, "viewer", "int32" },
    { 16, "chapters", S.BackupChapter, repeated = true },
    { 17, "categories", "int64", repeated = true },
    { 18, "tracking", S.BackupTracking, repeated = true },
    { 100, "favorite", "bool" },
    { 101, "chapterFlags", "int32" },
    { 103, "viewer_flags", "int32" },
    { 104, "history", S.BackupHistory, repeated = true },
    { 105, "updateStrategy", "enum" },
    { 106, "lastModifiedAt", "int64" }, -- SY sync, seconds
    { 107, "favoriteModifiedAt", "int64" },
    { 108, "excludedScanlators", "string", repeated = true },
    { 109, "version", "int64" },        -- SY sync
    { 110, "notes", "string" },
    { 111, "initialized", "bool" },
    { 112, "memo", "bytes" },
    { 113, "nextUpdate", "int64" },
})
S.BackupSource = M("BackupSource", {
    { 1, "name", "string" },
    { 2, "sourceId", "int64s", required = true },
})
S.BackupDeletedItem = M("BackupDeletedItem", { -- SyncYomi v2 delta tombstones
    { 1, "kind", "string" },
    { 2, "key", "string" },
    { 3, "seq", "int64" },
    { 4, "at", "int64" },
})
S.Backup = M("Backup", {
    { 1, "backupManga", S.BackupManga, repeated = true },
    { 2, "backupCategories", S.BackupCategory, repeated = true },
    { 101, "backupSources", S.BackupSource, repeated = true },
    -- 104 preferences, 105 source preferences, 106 extension stores and fork
    -- fields (SY 600+) are preserved raw in _unknown.
    { 11000, "deletions", S.BackupDeletedItem, repeated = true },
})

-- Preferences (read-only view; the records themselves stay raw in
-- backup._unknown so an export writes them back byte for byte).
-- Mihon app/.../data/backup/models/BackupPreference.kt (verified 2026-11):
--   BackupPreference { 1 key: string, 2 value: PreferenceValue }
--   BackupSourcePreferences { 1 sourceKey: string, 2 prefs: [BackupPreference] }
--   PreferenceValue is a kotlinx sealed class, encoded polymorphically as
--   { 1 type: serial name (fully qualified class name), 2 value: bytes of the
--   subclass message }, each subclass having its single `value` at tag 1.
-- Backup.kt: 104 backupPreferences, 105 backupSourcePreferences,
--   106 backupExtensionStores (older Mihon: BackupExtensionRepos, same tags 1-5).
S.PreferenceValue = M("PreferenceValue", {
    { 1, "type", "string" },
    { 2, "value", "bytes" },
})
S.BackupPreference = M("BackupPreference", {
    { 1, "key", "string", required = true },
    { 2, "value", S.PreferenceValue },
})
S.BackupSourcePreferences = M("BackupSourcePreferences", {
    { 1, "sourceKey", "string", required = true },
    { 2, "prefs", S.BackupPreference, repeated = true },
})
S.BackupExtensionStore = M("BackupExtensionStore", {
    { 1, "indexUrl", "string" },  -- old BackupExtensionRepos.baseUrl
    { 2, "name", "string" },
    { 3, "badgeLabel", "string" }, -- old shortName
    { 4, "contactWebsite", "string" },
    { 5, "signingKey", "string" }, -- old signingKeyFingerprint
})
S.BackupSettings = M("BackupSettings", { -- the root fields above, on their own
    { 104, "backupPreferences", S.BackupPreference, repeated = true },
    { 105, "backupSourcePreferences", S.BackupSourcePreferences, repeated = true },
    { 106, "backupExtensionStores", S.BackupExtensionStore, repeated = true },
})
-- Subclass simple name -> scalar kind of its `value` (tag 1).
local PREF_KINDS = {
    IntPreferenceValue = { "int32" }, LongPreferenceValue = { "int64" },
    FloatPreferenceValue = { "float" }, StringPreferenceValue = { "string" },
    BooleanPreferenceValue = { "bool" }, StringSetPreferenceValue = { "string", repeated = true },
}
local PREF_SCHEMAS = {}
for name, k in pairs(PREF_KINDS) do
    PREF_SCHEMAS[name] = M(name, { { 1, "value", k[1], repeated = k.repeated } })
end
local PREF_DEFAULTS = { IntPreferenceValue = 0, LongPreferenceValue = 0, FloatPreferenceValue = 0,
    StringPreferenceValue = "", BooleanPreferenceValue = false }
Backup.PREF_PACKAGE = "eu.kanade.tachiyomi.data.backup.models."
Backup.schema = S

-- -------------------------------------------------------------- codec layer
function Backup.decode(bytes)
    return PB.decode(S.Backup, Gzip.maybe_inflate(bytes))
end

function Backup.encode(backup)
    return PB.encode(S.Backup, backup)
end

function Backup.read(path)
    local f, err = io.open(path, "rb")
    if not f then error("Cannot open backup: " .. tostring(err), 0) end
    local data = f:read("*a")
    f:close()
    local ok, result = pcall(Backup.decode, data)
    if not ok then error("Not a valid Mihon/Tachiyomi backup: " .. tostring(result), 0) end
    return result
end

function Backup.write(path, backup, level)
    Gzip.write_file(path, Backup.encode(backup), level)
end

-- ------------------------------------------------------------ preferences
local function pref_value(pv)
    if type(pv) ~= "table" or type(pv.type) ~= "string" then return nil end
    local name = pv.type:match("([%w_]+)$")
    local schema = PREF_SCHEMAS[name or ""]
    if not schema then return nil end
    local ok, msg = pcall(PB.decode, schema, pv.value or "")
    if not ok then return nil end
    if name == "StringSetPreferenceValue" then return msg.value or {} end
    if msg.value == nil then return PREF_DEFAULTS[name] end
    return msg.value
end

--- App and source preferences of a decoded backup (Mihon "Create backup"
-- with "App settings" / "Source settings"; keys starting with __PRIVATE_
-- only when "Include private settings" was chosen). Reads the raw root
-- records, never changes the backup.
-- Returns { app = { [key] = value }, sources = { [sourceKey] = { [key] = value } },
--           extension_stores = { { indexUrl=, name= }... }, count = n }
-- Values: number (Int/Long/Float), string, boolean, or a list of strings.
function Backup.preferences(backup)
    local out = { app = {}, sources = {}, extension_stores = {}, count = 0 }
    local raws = type(backup) == "table" and backup[PB.UNKNOWN]
    if type(raws) ~= "table" or #raws == 0 then return out end
    local ok, root = pcall(PB.decode, S.BackupSettings, table.concat(raws))
    if not ok or type(root) ~= "table" then return out end
    for _, p in ipairs(root.backupPreferences or {}) do
        local v = pref_value(p.value)
        if p.key and v ~= nil then out.app[p.key] = v; out.count = out.count + 1 end
    end
    for _, sp in ipairs(root.backupSourcePreferences or {}) do
        local prefs = out.sources[sp.sourceKey] or {}
        for _, p in ipairs(sp.prefs or {}) do
            local v = pref_value(p.value)
            if p.key and v ~= nil then prefs[p.key] = v; out.count = out.count + 1 end
        end
        out.sources[sp.sourceKey] = prefs
    end
    for _, store in ipairs(root.backupExtensionStores or {}) do
        out.extension_stores[#out.extension_stores + 1] = { indexUrl = store.indexUrl, name = store.name }
    end
    return out
end

local PREF_TYPE_NAMES = { int = "IntPreferenceValue", long = "LongPreferenceValue", float = "FloatPreferenceValue",
    string = "StringPreferenceValue", bool = "BooleanPreferenceValue", stringset = "StringSetPreferenceValue" }

local function pref_record(p)
    local name = PREF_TYPE_NAMES[p.type] or p.type
    local schema = assert(PREF_SCHEMAS[name], "unknown preference type " .. tostring(p.type))
    return { key = p.key, value = { type = Backup.PREF_PACKAGE .. name, value = PB.encode(schema, { value = p.value }) } }
end

--- Raw root records for preferences, to append to backup._unknown (tests,
-- and anything that writes a backup with settings).
-- spec = { app = { { key=, type="int|long|float|string|bool|stringset", value= }... },
--          sources = { { source_key=, prefs = { same as app } }... } }
function Backup.preferenceRecords(spec)
    local records = {}
    for _, p in ipairs(spec.app or {}) do
        records[#records + 1] = PB.encode_record(104, S.BackupPreference, pref_record(p))
    end
    for _, sp in ipairs(spec.sources or {}) do
        local prefs = {}
        for i, p in ipairs(sp.prefs or {}) do prefs[i] = pref_record(p) end
        records[#records + 1] = PB.encode_record(105, S.BackupSourcePreferences,
            { sourceKey = sp.source_key, prefs = prefs })
    end
    for _, st in ipairs(spec.extension_stores or {}) do
        records[#records + 1] = PB.encode_record(106, S.BackupExtensionStore, st)
    end
    return records
end

--- Mihon's default backup file name, e.g. app.mihon_2026-11-28_21-05.tachibk
function Backup.filename(time)
    return os.date("app.mihon_%Y-%m-%d_%H-%M.tachibk", time or os.time())
end

-- --------------------------------------------------------------- utilities
local function hex(s)
    return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end
local function unhex(s)
    return (s:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end
Backup.hex, Backup.unhex = hex, unhex

local function hex_list(list)
    if not list or #list == 0 then return nil end
    local out = {}
    for i, raw in ipairs(list) do out[i] = hex(raw) end
    return out
end
local function unhex_list(list)
    if not list or #list == 0 then return nil end
    local out = {}
    for i, h in ipairs(list) do out[i] = unhex(h) end
    return out
end

local function secs(ms)
    if type(ms) ~= "number" or ms <= 0 then return nil end
    return math.floor(ms / 1000)
end
local function ms(s)
    if type(s) ~= "number" or s <= 0 then return 0 end
    return math.floor(s * 1000)
end

local function round_float(x)
    -- chapter numbers are float32 in the backup; 10.1 decodes as 10.100000381
    if type(x) ~= "number" then return nil end
    return tonumber(string.format("%.4f", x))
end

local function nonempty(s)
    if s == nil or s == "" then return nil end
    return s
end

local EMPTY_MEMO = "{}"

--- Mihon HttpSource.generateId(name, lang, versionId) as a decimal string.
function Backup.sourceId(name, lang, version)
    local ok, sha2 = pcall(require, "ffi/sha2")
    assert(ok, "ffi/sha2 unavailable")
    local digest = sha2.md5(name:lower() .. "/" .. lang .. "/" .. tostring(version or 1))
    local v = 0ULL
    for i = 1, 16, 2 do v = v * 256ULL + tonumber(digest:sub(i, i + 1), 16) end
    local bit = require("bit")
    v = bit.band(v, 0x7FFFFFFFFFFFFFFFULL)
    return (tostring(v):gsub("U?LL$", ""))
end

-- ------------------------------------------------------- source adapters
-- Mapping between Mihon (source id, relative url) and our (source id, item id).
local function path_of(url)
    if type(url) ~= "string" then return nil end
    local p = url:match("^https?://[^/]+(/.*)$")
    return p or (url:sub(1, 1) == "/" and url or nil)
end

local KNOWN = {
    mangadex = {
        mihon_id = "2499283573021220255", name = "MangaDex",
        manga_id = function(url) return url:match("^/manga/([%w%-]+)") end,
        manga_url = function(id) return "/manga/" .. id end,
        manga_web = function(id) return "https://mangadex.org/title/" .. id end,
        chapter_id = function(url) return url:match("^/chapter/([%w%-]+)") end,
        chapter_url = function(id) return "/chapter/" .. id end,
        chapter_web = function(id) return "https://mangadex.org/chapter/" .. id end,
    },
    weebcentral = {
        mihon_id = "2131019126180322627", name = "Weeb Central",
        manga_id = function(url) return url:match("^/series/([%w_%-]+)") end,
        manga_url = function(id, manga)
            local p = path_of(manga and manga.url)
            if p and p:match("^/series/([%w_%-]+)") == id then return p end
            return "/series/" .. id
        end,
        manga_web = function(id, url) return "https://weebcentral.com" .. (url or ("/series/" .. id)) end,
        chapter_id = function(url) return url:match("^/chapters/([%w_%-]+)") end,
        chapter_url = function(id) return "/chapters/" .. id end,
        chapter_web = function(id) return "https://weebcentral.com/chapters/" .. id end,
    },
}
Backup.KNOWN_SOURCES = KNOWN

-- The sources KomaHon once shipped as Lua code describe their Mihon
-- counterpart in `source.mihon` (removedsources.lua, mihonmap.lua); the app
-- registers them so their library entries still go in and out. The registry lives in package.loaded so it survives this
-- file being loaded again and is inherited by forked sync jobs.
local REGISTRY = package.loaded["mangalibrary.mihon_adapters"]
if not REGISTRY then
    REGISTRY = { by_id = {}, by_mihon = {}, by_name = {} }
    package.loaded["mangalibrary.mihon_adapters"] = REGISTRY
end
Backup.REGISTRY = REGISTRY

local function norm_name(name)
    return (tostring(name or ""):lower():gsub("%s*%(.-%)", ""):gsub("[^%w]", ""))
end

--- Register one of our sources (a table with .id and .mihon).
function Backup.registerSource(source)
    local m = type(source) == "table" and source.mihon
    if type(m) ~= "table" or not m.name or not source.id then return false end
    local ok, mihon_id = pcall(function()
        return m.id and tostring(m.id) or Backup.sourceId(m.name, m.lang or source.lang or "en", m.version_id or 1)
    end)
    if not ok then return false end
    local base = (source.base_url or ""):gsub("/$", "")
    local function abs(u)
        if type(u) ~= "string" then return u end
        if u:match("^https?://") or base == "" then return u end
        return base .. (u:sub(1, 1) == "/" and "" or "/") .. u
    end
    local function call(fn, ...)
        if not fn then return nil end
        local ok, v = pcall(fn, ...)
        if ok then return v end
        return nil
    end
    -- Our ids are usually site paths or absolute urls; anything else (API
    -- ids) has no web page we can build here.
    local function web(id)
        id = tostring(id or "")
        if id:match("^https?://") then return id end
        if id:sub(1, 1) == "/" and base ~= "" then return base .. id end
        return nil
    end
    local a = {
        mihon_id = mihon_id, name = m.name, lang = m.lang,
        manga_id = function(url, ctx) return call(m.manga_id, url, ctx) end,
        manga_url = function(id, manga, ctx) return call(m.manga_url, id, manga, ctx) or id end,
        manga_web = function(id) return web(id) end,
        manga_memo = function(id, manga) return call(m.manga_memo, id, manga) end,
        chapter_id = function(url, ctx) return call(m.chapter_id, url, ctx) end,
        chapter_url = function(id, chapter, ctx) return call(m.chapter_url, id, chapter, ctx) or id end,
        chapter_web = function(id) return web(id) end,
        chapter_memo = function(id, chapter, ctx) return call(m.chapter_memo, id, chapter, ctx) end,
    }
    REGISTRY.by_id[source.id] = a
    -- Prefer the first registration (the source the user has installed).
    if not REGISTRY.by_mihon[mihon_id] or source.prefer then REGISTRY.by_mihon[mihon_id] = source.id end
    local n = norm_name(m.name) .. "|" .. tostring(m.lang or "")
    if not REGISTRY.by_name[n] then REGISTRY.by_name[n] = source.id end
    return true
end

-- Suwayomi sources run the real Mihon extension, and their library ids are
-- the extension's own URLs (suwayomi.lua): Mihon URLs pass through as-is.
local function same(v) return v end
local function none() return nil end
local SUWAYOMI = {
    manga_id = same, manga_url = same, manga_web = none, manga_memo = none,
    chapter_id = same, chapter_url = same, chapter_web = none, chapter_memo = none,
}

local function adapter(our_source)
    local a = REGISTRY.by_id[our_source] or KNOWN[our_source]
    if a then return a end
    if type(our_source) == "string" and our_source:match("^suwayomi:%-?%d+$") then return SUWAYOMI end
    return nil
end

--- Default resolver: registered sources, then built-ins, else nil (caller
--- may map to Suwayomi).
function Backup.defaultResolve(mihon_id, name, lang)
    if REGISTRY.by_mihon[tostring(mihon_id)] then return REGISTRY.by_mihon[tostring(mihon_id)] end
    for our, a in pairs(KNOWN) do
        if a.mihon_id == mihon_id then return our end
    end
    if name then
        local n = norm_name(name)
        if lang and REGISTRY.by_name[n .. "|" .. lang] then return REGISTRY.by_name[n .. "|" .. lang] end
        if REGISTRY.by_name[n .. "|en"] then return REGISTRY.by_name[n .. "|en"] end
    end
    -- MangaDex in another language: same manga ids, different chapter set
    if name == "MangaDex" then return "mangadex" end
    if name == "Weeb Central" then return "weebcentral" end
    return nil
end

--- Our source id -> Mihon source id + name (nil when unknown).
function Backup.mihonSource(our_source, entry)
    if entry and entry.mihon and entry.mihon.source_id then
        return entry.mihon.source_id, entry.mihon.source_name
    end
    local a = REGISTRY.by_id[our_source] or KNOWN[our_source]
    if a then return a.mihon_id, a.name end
    local sid = type(our_source) == "string" and our_source:match("^suwayomi:(%-?%d+)$")
    -- (The name stored when the manga was added, for the backup's source list.)
    if sid then return sid, entry and type(entry.source_name) == "string" and entry.source_name or nil end
    return nil
end

-- ---------------------------------------------------------------- mappings
local STATUS = { [0] = "unknown", "ongoing", "completed", "unknown" --[[ 3 = LICENSED, kept in entry.mihon.status ]], "publishing_finished",
    "cancelled", "hiatus" }
local STATUS_REV = { unknown = 0, ongoing = 1, completed = 2, licensed = 3,
    publishing_finished = 4, cancelled = 5, hiatus = 6, on_hiatus = 6 }
local VIEWER = { [1] = "ltr", [2] = "rtl", [3] = "vertical", [4] = "webtoon", [5] = "webtoon" }
local VIEWER_REV = { ltr = 1, rtl = 2, vertical = 3, webtoon = 4 }

-- Mihon tracker ids (BaseTracker(id, ...) in app/.../data/track/*)
local TRACKERS = { [1] = "mal", [2] = "anilist", [3] = "kitsu", [4] = "shikimori",
    [5] = "bangumi", [6] = "komga", [7] = "mangaupdates", [8] = "kavita", [9] = "suwayomi",
    [10] = "hikka", [11] = "mangabaka", [12] = "comick" }
local TRACKERS_REV = {}
for id, name in pairs(TRACKERS) do TRACKERS_REV[name] = id end
TRACKERS_REV.myanimelist = 1
Backup.TRACKERS = TRACKERS

-- tracker status ints -> generic names (per tracker companion constants)
local STD = { [1] = "reading", [2] = "completed", [3] = "on_hold", [4] = "dropped",
    [5] = "plan_to_read", [6] = "rereading" }
local TRACK_STATUS = {
    mal = { [1] = "reading", [2] = "completed", [3] = "on_hold", [4] = "dropped",
        [6] = "plan_to_read", [7] = "rereading" },
    anilist = STD, kitsu = STD, shikimori = STD, comick = STD, mangabaka = STD,
    mangaupdates = { [0] = "reading", [1] = "plan_to_read", [2] = "completed",
        [3] = "dropped", [4] = "on_hold" },
    bangumi = { [1] = "plan_to_read", [2] = "completed", [3] = "reading", [4] = "on_hold",
        [5] = "dropped" },
    hikka = { [0] = "reading", [1] = "completed", [2] = "on_hold", [3] = "dropped",
        [4] = "plan_to_read", [5] = "rereading" },
    komga = { [1] = "plan_to_read", [2] = "reading", [3] = "completed" },
    kavita = { [1] = "plan_to_read", [2] = "reading", [3] = "completed" },
    suwayomi = { [1] = "plan_to_read", [2] = "reading", [3] = "completed" },
}
local function track_status_name(tracker, value)
    local t = TRACK_STATUS[tracker]
    return t and t[value] or nil
end
local function track_status_value(tracker, name, fallback)
    if type(name) == "number" then return name end
    local t = TRACK_STATUS[tracker]
    if t and name then
        for k, v in pairs(t) do if v == name then return k end end
    end
    return fallback or 0
end

-- ------------------------------------------------------------- toLibrary
local function merge_entry(into, from)
    -- two Mihon entries collapsed onto one of our keys (e.g. MangaDex en + es)
    into.favorite = into.favorite or from.favorite
    for _, field in ipairs({ "read", "bookmarks", "last_page" }) do
        for id, v in pairs(from[field] or {}) do
            if field == "last_page" then
                into.last_page[id] = math.max(into.last_page[id] or 0, v)
            elseif v then
                into[field][id] = true
            end
        end
    end
    local seen = {}
    for _, c in ipairs(into.chapters) do seen[c.id] = true end
    for _, c in ipairs(from.chapters) do
        if not seen[c.id] then into.chapters[#into.chapters + 1] = c end
    end
    if from.history and (not into.history or from.history.time > into.history.time) then
        into.history = from.history
    end
end

--- Convert a decoded backup to our library model.
-- opts.resolve_source(mihon_source_id, source_name) -> our source id | nil
--   It may return two more values, `holds` and `other`: then the source is
--   only used for manga the library already has (holds(manga_id) is true),
--   and `other` (or the fallbacks below) for the rest. App:mihonResolver
--   does this for the sources KomaHon no longer has.
-- opts.suwayomi_fallback = true maps unresolved sources to "suwayomi:<id>"
-- opts.include_unresolved = true also returns converted entries for sources
-- that could not be mapped (in result.unresolved, without library keys).
function Backup.toLibrary(backup, opts)
    opts = opts or {}
    local resolve = opts.resolve_source or Backup.defaultResolve
    local source_names = {}
    for _, s in ipairs(backup.backupSources or {}) do
        source_names[s.sourceId] = s.name
    end

    -- categories: manga reference categories by their `order`
    local cats = {}
    for _, c in ipairs(backup.backupCategories or {}) do cats[#cats + 1] = c end
    table.sort(cats, function(a, b) return (a.order or 0) < (b.order or 0) end)
    local by_order, names, category_meta, seen_names = {}, {}, {}, {}
    for _, c in ipairs(cats) do
        local name = c.name or ""
        if by_order[c.order or 0] == nil then by_order[c.order or 0] = name end
        if name ~= "" and name ~= "Default" and not seen_names[name] then
            seen_names[name] = true
            names[#names + 1] = name
            category_meta[name] = { order = c.order or 0, id = c.id, flags = c.flags,
                uid = c.uid, version = c.version, last_modified_at = c.lastModifiedAt,
                unknown_hex = hex_list(c[PB.UNKNOWN]) }
        end
    end

    local library, unresolved, unknown_sources, unresolved_manga = {}, {}, {}, {}
    local unknown_index = {}
    local stats = { manga = 0, chapters = 0, read = 0, skipped = 0, merged = 0, tracking = 0 }
    local total = #(backup.backupManga or {})

    for index, bm in ipairs(backup.backupManga or {}) do
        local mihon_id = bm.source or "0"
        local source_name = source_names[mihon_id]
        local our, holds, other = resolve(mihon_id, source_name)
        if our and holds then
            local old = adapter(our)
            local old_id = old and old.manga_id(bm.url or "", { memo = bm.memo, title = bm.title }) or bm.url
            if not (old_id and holds(old_id)) then our = other end
        end
        if not our and opts.suwayomi_fallback then our = "suwayomi:" .. mihon_id end
        -- opts.keep_unresolved (restore): a manga whose source this device
        -- lacks stays in the library as "mihon:<id>" with everything from
        -- the backup, so it can be migrated later and exports unchanged.
        local kept_aside = false
        if not our and opts.keep_unresolved then our = "mihon:" .. mihon_id; kept_aside = true end
        local a = our and adapter(our)
        local url = bm.url or ""
        local manga_ctx = { memo = bm.memo, title = bm.title }
        local manga_id = (a and a.manga_id(url, manga_ctx)) or url
        local entry = {
            source = our,
            manga = {
                id = manga_id,
                title = bm.title or "",
                url = a and a.manga_web(manga_id, url) or url,
                cover_url = nonempty(bm.thumbnailUrl),
                author = nonempty(bm.author),
                artist = nonempty(bm.artist),
                description = nonempty(bm.description),
                genres = bm.genre or {},
                status = STATUS[bm.status or 0] or "unknown",
            },
            favorite = bm.favorite ~= false, -- Mihon default is true
            categories = {},
            chapters = {},
            read = {}, bookmarks = {}, last_page = {},
            trackers = {},
            mihon = {
                source_id = mihon_id, source_name = source_name, url = url,
                status = bm.status, viewer_flags = bm.viewer_flags, viewer = bm.viewer,
                chapter_flags = bm.chapterFlags, update_strategy = bm.updateStrategy,
                notes = nonempty(bm.notes), initialized = bm.initialized,
                memo_hex = (bm.memo and bm.memo ~= EMPTY_MEMO and bm.memo ~= "") and hex(bm.memo) or nil,
                next_update = bm.nextUpdate, excluded_scanlators = bm.excludedScanlators,
                favorite_modified_at = bm.favoriteModifiedAt,
                date_added_ms = bm.dateAdded,
                version = bm.version, last_modified_at = bm.lastModifiedAt,
                unknown_hex = hex_list(bm[PB.UNKNOWN]),
                chapter_meta = {}, history = {},
            },
        }
        local added = secs(bm.dateAdded)
            or (bm.favoriteModifiedAt and bm.favoriteModifiedAt > 0 and bm.favoriteModifiedAt or nil)
        entry.date_added = added
        local flags = bm.viewer_flags or bm.viewer or 0
        entry.viewer = VIEWER[flags % 8]
        for _, order in ipairs(bm.categories or {}) do
            local name = by_order[order]
            if name and name ~= "" and name ~= "Default" then
                entry.categories[#entry.categories + 1] = name
            end
        end

        local id_by_url = {}
        for _, bc in ipairs(bm.chapters or {}) do
            local curl = bc.url or ""
            local cid = (a and a.chapter_id(curl, { memo = bc.memo, manga_id = manga_id, title = bm.title })) or curl
            id_by_url[curl] = cid
            entry.chapters[#entry.chapters + 1] = {
                id = cid,
                title = bc.name or "",
                url = a and a.chapter_web(cid) or curl,
                number = ((bc.chapterNumber or 0) >= 0) and round_float(bc.chapterNumber or 0) or nil,
                date_upload = secs(bc.dateUpload),
                scanlator = nonempty(bc.scanlator),
                mihon_url = curl,
            }
            if bc.read then entry.read[cid] = true; stats.read = stats.read + 1 end
            if bc.bookmark then entry.bookmarks[cid] = true end
            local lpr = bc.lastPageRead or 0
            if lpr > 0 then entry.last_page[cid] = lpr + 1 end -- Mihon: 0-based index
            local meta = {
                url = (((a and a.chapter_url(cid, nil, { manga_id = manga_id, title = bm.title })) or cid) ~= curl) and curl or nil,
                source_order = bc.sourceOrder, date_fetch = bc.dateFetch,
                version = bc.version, last_modified_at = bc.lastModifiedAt,
                memo_hex = (bc.memo and bc.memo ~= EMPTY_MEMO and bc.memo ~= "") and hex(bc.memo) or nil,
                unknown_hex = hex_list(bc[PB.UNKNOWN]),
                -- raw values our model rounds or offsets
                number_raw = bc.chapterNumber, last_page_raw = (lpr > 0 and lpr or nil),
            }
            if next(meta) then entry.mihon.chapter_meta[cid] = meta end
            stats.chapters = stats.chapters + 1
        end

        local latest
        for _, h in ipairs(bm.history or {}) do
            local cid = id_by_url[h.url] or (a and a.chapter_id(h.url or "", { manga_id = manga_id, title = bm.title })) or h.url
            if cid then
                entry.mihon.history[cid] = { last_read = h.lastRead or 0, duration = h.readDuration,
                    url = (id_by_url[h.url] == nil) and h.url or nil }
                local t = secs(h.lastRead)
                if t and (not latest or t > latest.time) then latest = { chapter_id = cid, time = t } end
            end
        end
        entry.history = latest

        for _, t in ipairs(bm.tracking or {}) do
            local name = TRACKERS[t.syncId] or ("tracker" .. tostring(t.syncId))
            local remote = (t.mediaIdInt and t.mediaIdInt ~= 0) and t.mediaIdInt or t.mediaId
            entry.trackers[name] = {
                remote_id = remote,
                title = nonempty(t.title),
                status = track_status_name(name, t.status or 0),
                progress = t.lastChapterRead and round_float(t.lastChapterRead) or 0,
                score = t.score and round_float(t.score) or 0,
                total_chapters = t.totalChapters or 0,
                url = nonempty(t.trackingUrl),
                mihon = { sync_id = t.syncId, status = t.status, library_id = t.libraryId,
                    started = t.startedReadingDate, finished = t.finishedReadingDate,
                    private = t.private, unknown_hex = hex_list(t[PB.UNKNOWN]) },
            }
            stats.tracking = stats.tracking + 1
        end

        if our then
            local key = our .. ":" .. manga_id
            if library[key] then
                merge_entry(library[key], entry)
                stats.merged = stats.merged + 1
            else
                library[key] = entry
                stats.manga = stats.manga + 1
            end
        end
        if not our or kept_aside then
            local u = unknown_index[mihon_id]
            if not u then
                u = { id = mihon_id, name = source_name, count = 0, kept = kept_aside }
                unknown_index[mihon_id] = u
                unknown_sources[#unknown_sources + 1] = u
            end
            u.count = u.count + 1
        end
        if not our then
            stats.skipped = stats.skipped + 1
            unresolved_manga[#unresolved_manga + 1] = bm
            if opts.include_unresolved then unresolved[#unresolved + 1] = entry end
        end
        if opts.progress and (index % 50 == 0 or index == total) then
            opts.progress(index, total)
        end
    end

    return {
        library = library,
        categories = names,
        category_meta = category_meta,
        unknown_sources = unknown_sources,
        unresolved = unresolved,
        unresolved_manga = unresolved_manga, -- raw BackupManga tables, for re-export
        stats = stats,
        root_unknown_hex = hex_list(backup[PB.UNKNOWN]),
    }
end

-- ----------------------------------------------------------- fromLibrary
local function sorted_keys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

local function float32(x)
    -- avoid writing NaN/inf; Mihon uses -1 for "unknown chapter number"
    if type(x) ~= "number" or x ~= x then return -1 end
    return x
end

--- Build one BackupManga from a library entry (nil when the source cannot be
-- expressed as a Mihon source). opts.category_order: name -> order.
function Backup.mangaFromEntry(key, entry, opts)
    opts = opts or {}
    local mihon = entry.mihon or {}
    local manga = entry.manga or {}
    local our = entry.source or (type(key) == "string" and key:match("^(.-):") ) or ""
    local sid, sname = Backup.mihonSource(our, entry)
    if not sid then return nil end
    local a = adapter(our)
    local id = manga.id or (type(key) == "string" and key:sub(#our + 2)) or ""
    local url = mihon.url or (a and a.manga_url(id, manga)) or path_of(manga.url) or id
    local manga_memo = mihon.memo_hex and unhex(mihon.memo_hex) or (a and a.manga_memo and a.manga_memo(id, manga)) or nil
    local chapter_ctx = { manga_id = id, title = manga.title, memo = manga_memo }
    local bm = {
        source = sid, url = url,
        title = manga.title or "",
        artist = manga.artist, author = manga.author, description = manga.description,
        genre = manga.genres,
        thumbnailUrl = manga.cover_url,
        favorite = entry.favorite and true or false,
        chapters = {}, categories = {}, tracking = {}, history = {},
        chapterFlags = mihon.chapter_flags,
        updateStrategy = mihon.update_strategy,
        notes = mihon.notes, initialized = mihon.initialized,
        memo = manga_memo,
        nextUpdate = mihon.next_update, excludedScanlators = mihon.excluded_scanlators,
        favoriteModifiedAt = mihon.favorite_modified_at,
        version = mihon.version, lastModifiedAt = mihon.last_modified_at,
        [PB.UNKNOWN] = unhex_list(mihon.unknown_hex),
    }
    -- status: keep Mihon's exact value when our mapping still agrees
    local st = STATUS_REV[manga.status or "unknown"] or 0
    if mihon.status and STATUS[mihon.status] == manga.status then st = mihon.status end
    bm.status = st
    -- dateAdded in ms; keep the original ms when the seconds still agree
    if entry.date_added then
        if mihon.date_added_ms and secs(mihon.date_added_ms) == entry.date_added then
            bm.dateAdded = mihon.date_added_ms
        else
            bm.dateAdded = ms(entry.date_added)
        end
    elseif mihon.date_added_ms then
        bm.dateAdded = mihon.date_added_ms
    end
    -- reader mode in the low 3 bits of viewer_flags, other bits preserved
    local flags = mihon.viewer_flags
    local mode = VIEWER_REV[entry.viewer or ""] or 0
    if flags ~= nil or mode ~= 0 then
        flags = flags or 0
        local old = VIEWER[flags % 8]
        if old ~= entry.viewer then flags = flags - flags % 8 + mode end
        bm.viewer_flags = flags
    end
    bm.viewer = mihon.viewer

    for _, name in ipairs(entry.categories or {}) do
        local order = opts.category_order and opts.category_order[name]
        if order then bm.categories[#bm.categories + 1] = order end
    end

    -- chapters: fetched list plus any chapter we only know state for
    local meta_all = mihon.chapter_meta or {}
    local read, bookmarks, last_page = entry.read or {}, entry.bookmarks or {}, entry.last_page or {}
    local done = {}
    local function add_chapter(c, cid, index)
        cid = tostring(cid)
        if done[cid] then return end
        done[cid] = true
        local meta = meta_all[cid] or {}
        local curl = meta.url or c.mihon_url or (a and a.chapter_url(cid, c, chapter_ctx)) or cid
        local number = c.number
        if meta.number_raw and number and round_float(meta.number_raw) == number then
            number = meta.number_raw
        end
        local lp = tonumber(last_page[cid])
        local lpr = 0
        if lp and lp > 0 then
            lpr = lp - 1
            if meta.last_page_raw and meta.last_page_raw + 1 == lp then lpr = meta.last_page_raw end
        end
        local date_upload = 0
        if c.date_upload then date_upload = ms(c.date_upload) end
        bm.chapters[#bm.chapters + 1] = {
            url = curl,
            name = c.title or c.name or (number and ("Chapter " .. tostring(number))) or "",
            scanlator = c.scanlator,
            read = read[cid] and true or false,
            bookmark = bookmarks[cid] and true or false,
            lastPageRead = lpr,
            dateFetch = meta.date_fetch or c.date_fetch_ms or 0,
            dateUpload = date_upload,
            chapterNumber = float32(number or -1),
            sourceOrder = meta.source_order or c.source_order or (index - 1),
            version = meta.version, lastModifiedAt = meta.last_modified_at,
            memo = meta.memo_hex and unhex(meta.memo_hex)
                or (a and a.chapter_memo and a.chapter_memo(cid, c, chapter_ctx)) or nil,
            [PB.UNKNOWN] = unhex_list(meta.unknown_hex),
        }
    end
    for i, c in ipairs(entry.chapters or {}) do
        if c.id ~= nil then add_chapter(c, c.id, i) end
    end
    if opts.state_only_chapters ~= false then
        local extra = {}
        for _, t in ipairs({ read, bookmarks, last_page, meta_all }) do
            for cid, v in pairs(t) do
                if v and not done[tostring(cid)] then extra[tostring(cid)] = true end
            end
        end
        local n = #bm.chapters
        for _, cid in ipairs(sorted_keys(extra)) do
            n = n + 1
            add_chapter({}, cid, n)
        end
    end
    -- the backup's chapter dateUpload/dateFetch need url lookup for history
    local url_by_id = {}
    for _, bc in ipairs(bm.chapters) do url_by_id[bc.url] = true end

    -- history: per-chapter Mihon history, updated with our latest read
    local hist = {}
    for cid, h in pairs(mihon.history or {}) do
        hist[tostring(cid)] = { last_read = h.last_read, duration = h.duration, url = h.url }
    end
    if entry.history and entry.history.chapter_id and entry.history.time then
        local cid = tostring(entry.history.chapter_id)
        local h = hist[cid] or {}
        local t = ms(entry.history.time)
        if not h.last_read or secs(h.last_read) ~= entry.history.time then
            h.last_read = math.max(h.last_read or 0, t)
        end
        hist[cid] = h
    end
    for _, cid in ipairs(sorted_keys(hist)) do
        local h = hist[cid]
        local meta = meta_all[cid] or {}
        local hurl = h.url or meta.url or (a and a.chapter_url(cid, nil, chapter_ctx)) or cid
        bm.history[#bm.history + 1] = { url = hurl, lastRead = h.last_read or 0,
            readDuration = h.duration }
    end

    for _, tname in ipairs(sorted_keys(entry.trackers or {})) do
        local t = entry.trackers[tname]
        local tm = type(t) == "table" and t.mihon or {}
        local sync_id = tm.sync_id or TRACKERS_REV[tname]
        if sync_id and type(t) == "table" then
            local status = tm.status
            if not status or track_status_name(tname, status) ~= t.status then
                status = track_status_value(tname, t.status, tm.status)
            end
            local remote = tonumber(t.remote_id) or 0
            bm.tracking[#bm.tracking + 1] = {
                syncId = sync_id, libraryId = tm.library_id or 0,
                mediaId = remote,
                trackingUrl = t.url or "", title = t.title or "",
                lastChapterRead = tonumber(t.progress) or 0,
                totalChapters = tonumber(t.total_chapters) or 0,
                score = tonumber(t.score) or 0,
                status = status,
                startedReadingDate = tm.started, finishedReadingDate = tm.finished,
                private = tm.private,
                [PB.UNKNOWN] = unhex_list(tm.unknown_hex),
            }
        end
    end
    return bm, sid, sname
end

--- Build a Mihon Backup from our library.
-- opts.all = true          include non-favorite entries (default: favorites
--                          plus entries with read chapters, like Mihon's
--                          "read entries not in library" option)
-- opts.category_meta       name -> { order=, id=, flags=, uid=, ... } (from toLibrary)
-- opts.root_unknown_hex    preserved top-level fields (preferences...) from toLibrary
-- opts.keys                explicit list of library keys to export
function Backup.fromLibrary(library, categories, opts)
    opts = opts or {}
    local meta = opts.category_meta or {}
    local backup = { backupManga = {}, backupCategories = {}, backupSources = {} }
    local category_order, used_orders = {}, {}
    for _, m in pairs(meta) do if m.order then used_orders[m.order] = true end end
    local next_order = 1
    for _, name in ipairs(categories or {}) do
        if name ~= "Default" then
            local m = meta[name] or {}
            local order = m.order
            if order == nil then
                while used_orders[next_order] do next_order = next_order + 1 end
                order = next_order
                used_orders[order] = true
            end
            category_order[name] = order
            backup.backupCategories[#backup.backupCategories + 1] = {
                name = name, order = order, id = m.id, flags = m.flags,
                uid = m.uid, version = m.version, lastModifiedAt = m.last_modified_at,
                [PB.UNKNOWN] = unhex_list(m.unknown_hex),
            }
        end
    end

    local function has_state(entry)
        for _, v in pairs(entry.read or {}) do if v then return true end end
        return entry.history ~= nil
    end
    local keys = opts.keys or sorted_keys(library or {})
    local sources, skipped = {}, {}
    for _, key in ipairs(keys) do
        local entry = library[key]
        local wanted
        if not entry then wanted = false
        elseif opts.include then wanted = opts.include(entry, key)
        else wanted = opts.all or entry.favorite or has_state(entry) end
        if entry and wanted then
            local bm, sid, sname = Backup.mangaFromEntry(key, entry, { category_order = category_order })
            if bm then
                backup.backupManga[#backup.backupManga + 1] = bm
                if not sources[sid] then sources[sid] = sname or "" end
                if sname and sname ~= "" then sources[sid] = sname end
            else
                skipped[#skipped + 1] = key
            end
        end
    end
    -- raw BackupManga from sources we cannot map (kept from an import/sync)
    for _, bm in ipairs(opts.extra_manga or {}) do
        backup.backupManga[#backup.backupManga + 1] = bm
        if bm.source and not sources[bm.source] then
            sources[bm.source] = (opts.extra_source_names or {})[bm.source] or ""
        end
    end
    for _, sid in ipairs(sorted_keys(sources)) do
        backup.backupSources[#backup.backupSources + 1] = { sourceId = sid, name = sources[sid] }
    end
    backup[PB.UNKNOWN] = unhex_list(opts.root_unknown_hex)
    return backup, skipped
end

--- Import helper: read a .tachibk file and merge it into an existing library
-- (backup wins only where it has more state: read OR, max progress).
function Backup.importFile(path, library, categories, opts)
    local converted = Backup.toLibrary(Backup.read(path), opts)
    library = library or {}
    categories = categories or {}
    local have = {}
    for _, c in ipairs(categories) do have[c] = true end
    for _, c in ipairs(converted.categories) do
        if not have[c] then categories[#categories + 1] = c; have[c] = true end
    end
    local added, updated = 0, 0
    for key, entry in pairs(converted.library) do
        local cur = library[key]
        if not cur then
            library[key] = entry
            added = added + 1
        else
            cur.read = cur.read or {}
            cur.bookmarks = cur.bookmarks or {}
            cur.last_page = cur.last_page or {}
            cur.chapters = cur.chapters or {}
            merge_entry(cur, entry)
            cur.mihon = cur.mihon or entry.mihon
            cur.trackers = cur.trackers or {}
            for name, t in pairs(entry.trackers or {}) do
                if not cur.trackers[name] then cur.trackers[name] = t end
            end
            if not cur.categories or #cur.categories == 0 then cur.categories = entry.categories end
            if not cur.date_added then cur.date_added = entry.date_added end
            updated = updated + 1
        end
    end
    converted.stats.added, converted.stats.updated = added, updated
    return library, categories, converted
end

return Backup
