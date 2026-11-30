-- Move settings to the e-reader without typing secrets on an e-ink keyboard.
--
-- Accepted input (bytes from a download or a local file):
--   * our JSON settings file  {"mangalibrary_config": 1, ...}  (see README.md
--     and tools/config-template.json)
--   * a Mihon / TachiyomiSY / Komikku backup (.tachibk, gzip or raw protobuf);
--     the library is restored, and with "Include private settings" also the
--     SyncYomi host/API key and tracker logins
--   * a plain text file whose whole content is one http(s) link to one of the
--     above (followed once)
--
--   local CI = dofile(HERE .. "configimport.lua")
--   local parsed = CI.prepare(http, { url = "https://..." } or { path = "/..." },
--                             { resolve_source = app:mihonResolver(), suwayomi_fallback = bool })
--   local summary = CI.summary(app, parsed)   -- { lines = {...}, warnings = {...}, changes = n }
--   local report = CI.apply(app, parsed, { merge = function(restored) return added, updated end })
--   local text = CI.export(app)               -- our JSON, contains secrets
--
-- Nothing here logs or returns a secret in a message: summaries show "••••".
-- No UI widgets are loaded (testable with plain LuaJIT + the KOReader runtime).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local json = require("dkjson")

local CI = {}
CI.VERSION = 1
CI.MAX_BYTES = 20 * 1024 * 1024        -- download / file size limit
CI.MAX_JSON_BYTES = 1024 * 1024         -- our JSON format is a few KB
CI.MAX_INFLATED = 160 * 1024 * 1024     -- decompressed .tachibk (zip-bomb guard)
CI.DEFAULT_PATHS = { "/mnt/onboard/mangalibrary-config.json" }
CI.MASK = "••••"

-- Mihon tracker ids (BaseTracker(<id>L, ...) in Mihon's data/track/*/*.kt,
-- verified 2026-11) -> our tracker ids. Komga 6, Kavita 8, Suwayomi 9,
-- Hikka 10, MangaBaka 11, Comick 12 have no counterpart here.
CI.MIHON_TRACKERS = { [1] = "mal", [2] = "anilist", [3] = "kitsu", [4] = "shikimori", [5] = "bangumi",
    [7] = "mangaupdates" }
CI.TRACKER_NAMES = { anilist = "AniList", mal = "MyAnimeList", kitsu = "Kitsu", mangaupdates = "MangaUpdates",
    shikimori = "Shikimori", bangumi = "Bangumi" }
CI.TRACKER_ORDER = { "anilist", "mal", "kitsu", "mangaupdates", "shikimori", "bangumi" }
local TRACKER_ALIASES = { myanimelist = "mal", anilist = "anilist", mal = "mal", kitsu = "kitsu",
    mangaupdates = "mangaupdates", shikimori = "shikimori", bangumi = "bangumi" }

-- ------------------------------------------------------------------ helpers
local function trim(s) return type(s) == "string" and (s:match("^%s*(.-)%s*$")) or nil end

-- A printable single-line string (no control characters), at most `max` bytes.
local function text(v, max)
    if type(v) ~= "string" then return nil end
    v = trim(v)
    if v == "" or #v > (max or 512) or v:find("[%z\1-\31\127]") then return nil end
    return v
end

-- Tokens and keys: no whitespace or control characters.
local function secret(v, min, max)
    v = text(v, max or 8192)
    if not v or #v < (min or 1) or v:find("%s") then return nil end
    return v
end

local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end
local function int(v)
    if type(v) == "string" and v:match("^%-?%d+$") then v = tonumber(v) end
    if finite(v) and v == math.floor(v) then return v end
    return nil
end

local function host_of(url) return type(url) == "string" and url:match("^%a+://([^/:?#]+)") or nil end

-- LAN / loopback hosts: plain http is acceptable there.
function CI.isLocalHost(host)
    host = (host or ""):lower()
    if host == "localhost" or host:match("%.local$") or host:match("%.lan$") or host:match("%.home%.arpa$") then
        return true
    end
    local a, b = host:match("^(%d+)%.(%d+)%.%d+%.%d+$")
    a, b = tonumber(a), tonumber(b)
    if not a then return false end
    return a == 10 or a == 127 or (a == 192 and b == 168) or (a == 172 and b >= 16 and b <= 31)
        or (a == 169 and b == 254) or (a == 100 and b >= 64 and b <= 127) -- CGNAT (Tailscale)
end

-- http(s) URL, no spaces, no user:password@, sane length.
local function url_value(v, allow_http)
    v = text(v, 2048)
    if not v or v:find("%s") then return nil end
    local scheme, rest = v:match("^(%a+)://(.+)$")
    scheme = scheme and scheme:lower()
    if scheme ~= "https" and not (scheme == "http" and allow_http ~= false) then return nil end
    local authority = rest:match("^([^/?#]+)")
    if not authority or authority:find("@") then return nil end
    if not authority:match("^[%w%.%-]+$") and not authority:match("^[%w%.%-]+:%d+$")
        and not authority:match("^%[[%x:]+%]:?%d*$") then return nil end
    return v
end
CI.urlValue = url_value

--- "https://host:port/path" without query, fragment or credentials, for display.
function CI.displayUrl(url)
    if type(url) ~= "string" then return "?" end
    local shown = url:gsub("[?#].*$", "")
    if #shown > 60 then shown = shown:sub(1, 57) .. "…" end
    return shown
end

--- Share pages -> raw content for a few common hosts (GitHub, Gist, Pastebin,
-- Dropbox). Anything else is returned unchanged.
function CI.rawUrl(url)
    url = trim(url) or ""
    local user, repo, rest = url:match("^https://github%.com/([^/]+)/([^/]+)/blob/(.+)$")
    if user then return "https://raw.githubusercontent.com/" .. user .. "/" .. repo .. "/" .. rest end
    local paste = url:match("^https?://pastebin%.com/(%w+)$")
    if paste then return "https://pastebin.com/raw/" .. paste end
    if url:match("^https://www%.dropbox%.com/") then
        if url:find("[?&]dl=0") then return (url:gsub("([?&])dl=0", "%1dl=1")) end
        if not url:find("[?&]dl=1") and not url:find("[?&]raw=1") then
            return url .. (url:find("?", 1, true) and "&" or "?") .. "dl=1"
        end
    end
    return url
end

local function sorted_keys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

-- ------------------------------------------------------------ preferences
-- app.prefs keys we accept from a settings file, with type checks (the
-- defaults live in app.lua DEFAULT_PREFS). State such as
-- last_library_update is deliberately not importable.
local function is_bool(v) return type(v) == "boolean" end
local function int_range(lo, hi) return function(v) return int(v) ~= nil and v >= lo and v <= hi end end
local function enum(...)
    local set = {}
    for _, v in ipairs({ ... }) do set[v] = true end
    return function(v) return type(v) == "string" and set[v] == true end
end
local function ident(v) return type(v) == "string" and #v <= 40 and v:match("^[%w_]+$") ~= nil end
local function flags(v)
    if type(v) ~= "table" then return false end
    local n = 0
    for k, x in pairs(v) do
        n = n + 1
        if n > 200 or type(k) ~= "string" or #k > 40 or not k:match("^[%w_%-]+$") or type(x) ~= "boolean" then
            return false
        end
    end
    return true
end
CI.PREFS = {
    library_columns = int_range(0, 8), library_display = enum("grid", "list"),
    library_sort = ident, library_sort_desc = is_bool, library_filter = flags,
    show_unread_badge = is_bool, show_download_badge = is_bool, show_lang_badge = is_bool,
    show_category_tabs = is_bool, show_category_counts = is_bool,
    chapter_sort = ident, chapter_sort_desc = is_bool, chapter_filter = flags,
    downloaded_only = is_bool, incognito = is_bool, start_in_manga = is_bool,
    show_continue_button = is_bool, sync_auto = is_bool,
    auto_download_new = is_bool, auto_download_limit = int_range(1, 1000),
    delete_after_read = is_bool, download_ahead = int_range(0, 50),
    update_only_ongoing = is_bool, update_skip_unread = is_bool, update_on_open = is_bool,
    reader_mode = enum("ltr", "rtl", "vertical", "webtoon"), reader_fit = enum("page", "width"),
    tracker_auto_update = is_bool, double_tap_zoom = is_bool,
    browse_langs = flags, show_nsfw = is_bool, open_next_at_end = enum("transition", "always"),
    sleep_screen = enum("page", "page_always", "logo", "name", "text"),
}

-- Tracker credential fields (see TRACKING.md / trackers/*.lua `T.login`).
local SECRET_FIELDS = { token = true, refresh_token = true, client_secret = true }
local TRACKER_FIELDS = {
    token = function(v) return secret(v, 8, 8192) end,
    refresh_token = function(v) return secret(v, 8, 8192) end,
    client_secret = function(v) return secret(v, 1, 512) end,
    expires = function(v) v = int(v); return v and v > 0 and v < 1e11 and v or nil end,
    username = function(v) return text(v, 256) end,
    nickname = function(v) return text(v, 256) end,
    user_id = function(v) return int(v) or text(v, 64) end,
    score_format = function(v) return ident(v) and v or nil end,
    rating_system = function(v) return ident(v) and v or nil end,
    client_id = function(v) return secret(v, 1, 512) end,
    redirect_uri = function(v) return url_value(v) or (text(v, 512) and v:match("^[%w%.%-+]+:") and v) or nil end,
    app_name = function(v) return text(v, 128) end,
}
CI.TRACKER_FIELDS = TRACKER_FIELDS

local function clean_tracker(id, v, warn)
    if type(v) == "string" then v = { token = v } end
    if type(v) ~= "table" then warn(CI.TRACKER_NAMES[id] .. ": expected an object with a token"); return nil end
    local creds = {}
    for field, raw in pairs(v) do
        local check = TRACKER_FIELDS[field]
        if check then
            local value = check(raw)
            if value ~= nil then creds[field] = value
            elseif raw ~= nil and raw ~= "" then warn(CI.TRACKER_NAMES[id] .. ": ignored invalid " .. field) end
        elseif type(field) == "string" and field:sub(1, 1) ~= "_" then
            warn(CI.TRACKER_NAMES[id] .. ": ignored unknown field " .. field)
        end
    end
    if not creds.token then
        warn(CI.TRACKER_NAMES[id] .. ": no valid token, skipped")
        return nil
    end
    if id == "anilist" and not creds.expires then
        local ok, C = pcall(dofile, HERE .. "trackers/common.lua")
        if ok and type(C) == "table" and C.jwt_exp then creds.expires = C.jwt_exp(creds.token) end
    end
    return creds
end

-- ------------------------------------------------------------- our format
--- Validate a decoded JSON settings document. Returns config, warnings.
-- Raises (with a user-facing message, never secrets) when it is not ours.
function CI.sanitize(doc)
    if type(doc) ~= "table" then error("Not a KomaHon settings file", 0) end
    local version = doc.mangalibrary_config
    if version == nil then error('Not a KomaHon settings file (no "mangalibrary_config": 1)', 0) end
    version = int(version)
    if not version or version < 1 then error("Invalid settings file version", 0) end
    if version > CI.VERSION then
        error("This settings file was made by a newer KomaHon (format " .. version .. "). Update the plugin.", 0)
    end
    local warnings = {}
    local function warn(s) warnings[#warnings + 1] = s end
    local config = {}
    local known = { mangalibrary_config = true, exported_at = true, exported_by = true, syncyomi = true,
        trackers = true, extension_repos = true, suwayomi = true, enabled_sources = true, prefs = true }
    for _, k in ipairs(sorted_keys(doc)) do
        if not known[k] and not (type(k) == "string" and k:sub(1, 1) == "_") then
            warn("Ignored unknown setting: " .. tostring(k))
        end
    end

    if doc.syncyomi ~= nil then
        local s = doc.syncyomi
        if type(s) ~= "table" then warn("syncyomi: expected an object")
        else
            local cfg = {}
            if s.url ~= nil and s.url ~= "" then
                cfg.url = url_value(s.url)
                if cfg.url then cfg.url = cfg.url:gsub("/+$", "") else warn("syncyomi: invalid url") end
            end
            if s.api_key ~= nil and s.api_key ~= "" then
                cfg.api_key = secret(s.api_key, 1, 4096)
                if not cfg.api_key then warn("syncyomi: invalid api_key") end
            end
            if next(cfg) then config.syncyomi = cfg end
        end
    end

    if doc.trackers ~= nil then
        if type(doc.trackers) ~= "table" then warn("trackers: expected an object")
        else
            local out = {}
            for _, name in ipairs(sorted_keys(doc.trackers)) do
                local id = TRACKER_ALIASES[type(name) == "string" and name:lower() or ""]
                if not id then
                    if not (type(name) == "string" and name:sub(1, 1) == "_") then
                        warn("trackers: unknown service " .. tostring(name))
                    end
                else
                    out[id] = clean_tracker(id, doc.trackers[name], warn)
                end
            end
            if next(out) then config.trackers = out end
        end
    end

    if doc.extension_repos ~= nil then
        if type(doc.extension_repos) ~= "table" then warn("extension_repos: expected a list")
        else
            local list, seen = {}, {}
            for i, u in ipairs(doc.extension_repos) do
                local url = url_value(u)
                if not url then warn("extension_repos: entry " .. i .. " is not an http(s) URL")
                elseif not seen[url] and #list < 50 then seen[url] = true; list[#list + 1] = url end
            end
            if #list > 0 then config.extension_repos = list end
        end
    end

    if doc.suwayomi ~= nil then
        local s = doc.suwayomi
        if type(s) ~= "table" then warn("suwayomi: expected an object")
        else
            local cfg = { url = url_value(s.url) }
            if not cfg.url then warn("suwayomi: missing or invalid url, skipped")
            else
                cfg.url = cfg.url:gsub("/+$", "")
                if s.username ~= nil and s.username ~= "" then
                    cfg.username = text(s.username, 256)
                    if not cfg.username then warn("suwayomi: invalid username") end
                end
                if s.password ~= nil and s.password ~= "" then
                    cfg.password = text(s.password, 1024)
                    if not cfg.password then warn("suwayomi: invalid password") end
                end
                if s.auth_mode ~= nil then
                    if enum("basic", "ui_login", "none")(s.auth_mode) then cfg.auth_mode = s.auth_mode
                    else warn("suwayomi: auth_mode must be basic, ui_login or none") end
                end
                if s.avif_proxy ~= nil then
                    if type(s.avif_proxy) == "boolean" then cfg.avif_proxy = s.avif_proxy
                    else warn("suwayomi: avif_proxy must be true or false") end
                end
                config.suwayomi = cfg
            end
        end
    end

    if doc.enabled_sources ~= nil then
        local src = doc.enabled_sources
        local list = {}
        if type(src) == "table" and src[1] == nil and next(src) then -- map form {id = true}
            for _, k in ipairs(sorted_keys(src)) do if src[k] == true then list[#list + 1] = k end end
        elseif type(src) == "table" then
            for _, v in ipairs(src) do list[#list + 1] = v end
        else warn("enabled_sources: expected a list of source ids") end
        local ids = {}
        for _, id in ipairs(list) do
            if type(id) == "string" and #id <= 64 and id:match("^[a-z0-9_.%-]+$") then ids[#ids + 1] = id
            else warn("enabled_sources: invalid id " .. tostring(id)) end
            if #ids >= 500 then break end
        end
        if #ids > 0 then config.enabled_sources = ids end
    end

    if doc.prefs ~= nil then
        if type(doc.prefs) ~= "table" then warn("prefs: expected an object")
        else
            local prefs = {}
            for _, k in ipairs(sorted_keys(doc.prefs)) do
                local check = CI.PREFS[k]
                if not check then warn("prefs: ignored unknown setting " .. tostring(k))
                elseif check(doc.prefs[k]) then prefs[k] = doc.prefs[k]
                else warn("prefs: invalid value for " .. k) end
            end
            if next(prefs) then config.prefs = prefs end
        end
    end
    return config, warnings
end

-- --------------------------------------------------------- Mihon settings
-- Preference keys (verified 2026-11 against the sources named here):
--   Mihon TrackPreferences.kt: Preference.privateKey(...) = "__PRIVATE_" ..
--     "track_token_<id>", "pref_mangasync_username_<id>",
--     "pref_mangasync_password_<id>", "pref_mangasync_displayname_<id>",
--     "pref_tracker_auth_expired_<id>"; plain "anilist_score_type".
--   TachiyomiSY SyncPreferences.kt: plain "sync_client_host",
--     "sync_client_api_key", "sync_service" (1 = SyncYomi).
--   Komikku SyncPreferences.kt: plain "connection_sync_client_host",
--     "connection_sync_client_api_key", "sync_service".
-- Private keys are only in a backup made with "Include private settings";
-- the SyncYomi host/key are plain keys, in any backup with app settings.
-- Unverified: the "__PRIVATE_" spellings of the sync keys are only checked
-- in case a fork moves them there; no fork was seen doing so.
local SYNC_HOST_KEYS = { "sync_client_host", "connection_sync_client_host",
    "__PRIVATE_sync_client_host", "__PRIVATE_connection_sync_client_host" }
local SYNC_KEY_KEYS = { "sync_client_api_key", "connection_sync_client_api_key",
    "__PRIVATE_sync_client_api_key", "__PRIVATE_connection_sync_client_api_key" }
local ANILIST_FORMATS = { POINT_100 = true, POINT_10 = true, POINT_10_DECIMAL = true, POINT_5 = true, POINT_3 = true }

local function first_string(prefs, keys)
    for _, k in ipairs(keys) do
        local v = prefs[k]
        if type(v) == "string" and trim(v) ~= "" then return trim(v), k end
    end
end

local function decode_json(s)
    if type(s) ~= "string" or s == "" or #s > 65536 then return nil end
    local ok, v = pcall(json.decode, s)
    return ok and type(v) == "table" and v or nil
end

local function oauth_expiry(o)
    local created, expires_in = int(o.created_at), int(o.expires_in)
    if created and expires_in then return created + expires_in end
end

-- One Mihon tracker login -> our credentials table (or nil, reason).
-- What Mihon stores (Mihon data/track/*, verified 2026-11):
--   AniList: username = user id, password = access token,
--            token = {"access_token","expires"(epoch ms)}
--   MAL:     username = MAL name, password = access token,
--            token = {"refresh_token","access_token","expires_in","created_at"} (s)
--   Kitsu:   username = login name/e-mail, password = Kitsu user id,
--            token = {"access_token","created_at","expires_in","refresh_token"}
--   Shikimori: username = user id, password = access token, token as Kitsu
--   Bangumi: username = user name, password = access token, token as Kitsu
--   MangaUpdates: username = uid, password = session token, no token pref
local function mihon_tracker(id, p, mihon_id)
    -- Current Mihon keys carry the __PRIVATE_ prefix; installs that started
    -- on older Tachiyomi versions can still hold the unprefixed ones (seen in
    -- a real TachiyomiSY sync upload: private token "null", login unprefixed).
    local function pref(name)
        local v = p["__PRIVATE_" .. name]
        if v == nil or v == "" or v == "null" then v = p[name] end
        if v == "null" then v = nil end
        return v
    end
    local prefix = "__PRIVATE_"
    local user = trim(pref("pref_mangasync_username_" .. mihon_id))
    local pass = trim(pref("pref_mangasync_password_" .. mihon_id))
    local display = text(pref("pref_mangasync_displayname_" .. mihon_id), 256)
    local oauth = decode_json(pref("track_token_" .. mihon_id)) or {}
    if (not user or user == "") and (not pass or pass == "") and not oauth.access_token then return nil end
    if p[prefix .. "pref_tracker_auth_expired_" .. mihon_id] == true then
        return nil, "login had expired on the phone"
    end
    local creds = {}
    if id == "anilist" then
        creds.token = oauth.access_token or pass
        local exp = int(oauth.expires)
        if exp then creds.expires = exp > 1e11 and math.floor(exp / 1000) or exp end
        creds.user_id = int(user)
        creds.username = display
        local fmt = p.anilist_score_type
        if ANILIST_FORMATS[fmt or ""] then creds.score_format = fmt end
    elseif id == "mal" then
        creds.token = oauth.access_token or pass
        creds.refresh_token = oauth.refresh_token
        creds.expires = oauth_expiry(oauth)
        creds.username = user ~= "" and user or display
    elseif id == "kitsu" then
        creds.token = oauth.access_token
        creds.refresh_token = oauth.refresh_token
        creds.expires = oauth_expiry(oauth)
        creds.username = display or user
        creds.user_id = pass -- Kitsu keeps the user id in the password slot
    elseif id == "shikimori" then
        creds.token = oauth.access_token or pass
        creds.refresh_token = oauth.refresh_token
        creds.expires = oauth_expiry(oauth)
        creds.user_id = user
        creds.username = display
    elseif id == "bangumi" then
        creds.token = oauth.access_token or pass
        creds.refresh_token = oauth.refresh_token
        creds.expires = oauth_expiry(oauth)
        creds.username = user ~= "" and user or display
    elseif id == "mangaupdates" then
        creds.token = pass
        creds.user_id = int(user)
        creds.username = display
    end
    local cleaned = {}
    for field, v in pairs(creds) do
        local value = TRACKER_FIELDS[field] and TRACKER_FIELDS[field](v)
        if value ~= nil then cleaned[field] = value end
    end
    if not cleaned.token then return nil, "no usable token in the backup" end
    if cleaned.expires and cleaned.expires < os.time() and not cleaned.refresh_token then
        return nil, "the token has expired"
    end
    return cleaned
end

--- Settings carried by a Mihon backup (Backup.preferences output) in our
-- config shape. Returns config, notes, info = { private = bool, count = n }.
function CI.fromMihonPreferences(prefs)
    prefs = prefs or {}
    local p = prefs.app or {}
    local config, notes = {}, {}
    local info = { count = prefs.count or 0, private = false }
    for k in pairs(p) do
        if type(k) == "string" and k:sub(1, 10) == "__PRIVATE_" then info.private = true; break end
    end
    local key = first_string(p, SYNC_KEY_KEYS)
    local host = first_string(p, SYNC_HOST_KEYS)
    if key then
        local cfg = { api_key = secret(key, 1, 4096) }
        local url = host and url_value(host)
        if url then cfg.url = url:gsub("/+$", "")
        else notes[#notes + 1] = "SyncYomi: the backup has an API key but no server address" end
        if not cfg.api_key then cfg.api_key = nil; notes[#notes + 1] = "SyncYomi: invalid API key in the backup" end
        if p.sync_service ~= nil and p.sync_service ~= 1 then
            notes[#notes + 1] = "SyncYomi is not the selected sync service on the phone (imported anyway)"
        end
        if next(cfg) then config.syncyomi = cfg end
    end
    local trackers = {}
    for mihon_id, id in pairs(CI.MIHON_TRACKERS) do
        local creds, why = mihon_tracker(id, p, mihon_id)
        if creds then trackers[id] = creds
        elseif why then notes[#notes + 1] = CI.TRACKER_NAMES[id] .. ": not imported (" .. why .. ")" end
    end
    if next(trackers) then config.trackers = trackers end
    if info.count > 0 and not info.private then
        notes[#notes + 1] = "The backup has no private settings, so tracker logins are not in it " ..
            "(Mihon: Create backup → Include private settings)."
    end
    local stores = prefs.extension_stores or {}
    if #stores > 0 then
        notes[#notes + 1] = #stores .. " Mihon extension repositor" .. (#stores == 1 and "y" or "ies") ..
            " not used (APK extensions run through a Suwayomi server)"
    end
    return config, notes, info
end

-- ----------------------------------------------------------------- parsing
local function load_backup_module()
    return dofile(HERE .. "backup.lua")
end

local function decode_backup(bytes)
    local Backup = load_backup_module()
    local raw = bytes
    if Backup.Gzip.is_gzip(bytes) then
        local ok, inflated = pcall(Backup.Gzip.inflate, bytes, CI.MAX_INFLATED)
        if not ok then error("Not a valid backup: " .. tostring(inflated), 0) end
        raw = inflated
    end
    local ok, backup = pcall(Backup.PB.decode, Backup.schema.Backup, raw)
    if not ok or type(backup) ~= "table" then error("Not a valid Mihon backup", 0) end
    return backup, Backup
end

local function looks_like_backup(backup, prefs)
    return #(backup.backupManga or {}) > 0 or #(backup.backupCategories or {}) > 0
        or #(backup.backupSources or {}) > 0 or prefs.count > 0 or #prefs.extension_stores > 0
end

--- Recognize and validate `bytes`. Returns parsed:
--   { kind = "config", config =, warnings = }
--   { kind = "backup", config =, warnings =, backup = <decoded>, info = }
--   { kind = "link", link = url }
-- Raises with a user-facing message for anything else.
function CI.parse(bytes)
    if type(bytes) ~= "string" or #bytes == 0 then error("The file is empty", 0) end
    if #bytes > CI.MAX_BYTES then error("The file is larger than 20 MB", 0) end
    local is_gzip = #bytes >= 2 and bytes:byte(1) == 0x1f and bytes:byte(2) == 0x8b
    if not is_gzip then
        local body = bytes:gsub("^\239\187\191", "") -- UTF-8 BOM
        local first = body:match("^%s*(.)")
        if first == "{" then
            if #body > CI.MAX_JSON_BYTES then error("Settings file is too large (over 1 MB)", 0) end
            local ok, doc, _, err = pcall(json.decode, body)
            if not ok or type(doc) ~= "table" then
                error("Settings file is not valid JSON" .. (ok and err and (": " .. tostring(err)) or ""), 0)
            end
            local config, warnings = CI.sanitize(doc)
            return { kind = "config", config = config, warnings = warnings }
        end
        if first == "<" then
            error("The link returned a web page, not the file. Use the raw link (e.g. GitHub \"Raw\").", 0)
        end
        local line = trim(body)
        if line and #line <= 2048 and not line:find("%s") and line:match("^[Hh][Tt][Tt][Pp][Ss]?://") then
            local url = url_value(CI.rawUrl(line))
            if not url then error("The file holds a link that is not a valid http(s) URL", 0) end
            return { kind = "link", link = url }
        end
    end
    local ok, backup, Backup = pcall(decode_backup, bytes)
    if not ok then
        if is_gzip then error(backup, 0) end
        error("Not recognized: expected a KomaHon settings file (.json), a Mihon backup (.tachibk) " ..
            "or a text file with a link to one", 0)
    end
    local prefs = Backup.preferences(backup)
    if not looks_like_backup(backup, prefs) then
        error("Not recognized: the file is neither a settings file nor a Mihon backup", 0)
    end
    local config, notes, info = CI.fromMihonPreferences(prefs)
    return { kind = "backup", config = config, warnings = notes, backup = backup, info = info }
end

-- ---------------------------------------------------------------- loading
local function check_link_scheme(url)
    local scheme = url:match("^(%a+)://"):lower()
    if scheme == "http" and not CI.isLocalHost(host_of(url)) then
        error("Use an https:// link: the file contains passwords (plain http is only allowed on your home network)", 0)
    end
    return scheme == "http"
end

--- Download a link (size-limited; http only for LAN hosts).
function CI.fetch(http, url)
    local clean = url_value(CI.rawUrl(url))
    if not clean then error("Enter an http(s) link", 0) end
    local allow_http = check_link_scheme(clean)
    local body = http:request{ url = clean, method = "GET", max_bytes = CI.MAX_BYTES, allow_http = allow_http,
        headers = { Accept = "application/json, application/octet-stream, text/plain, */*" } }
    if type(body) == "table" then body = body.body end
    if type(body) ~= "string" then error("Empty response", 0) end
    return body
end

--- Read a local file with the same size limit.
function CI.readFile(path)
    local f, err = io.open(path, "rb")
    if not f then error("Cannot open " .. tostring(path) .. ": " .. tostring(err), 0) end
    local size = f:seek("end")
    if size and size > CI.MAX_BYTES then f:close(); error("The file is larger than 20 MB", 0) end
    f:seek("set", 0)
    local data = f:read("*a")
    f:close()
    return data
end

--- Bytes from source {url=} or {path=}, then parse. A link file is followed
-- once (one redirect level), never further.
function CI.load(http, source)
    local bytes
    if source.url then bytes = CI.fetch(http, source.url)
    elseif source.path then bytes = CI.readFile(source.path)
    elseif source.bytes then bytes = source.bytes
    else error("Nothing to import", 0) end
    local parsed = CI.parse(bytes)
    if parsed.kind == "link" then
        if not http then error("This file holds a link; import it with Wi-Fi on", 0) end
        local link = parsed.link
        parsed = CI.parse(CI.fetch(http, link))
        if parsed.kind == "link" then error("The link points to another link; use the direct link to the file", 0) end
        parsed.via = link
    end
    return parsed
end

--- Everything up to the confirmation, suitable for a background job (the
-- result crosses a process boundary: plain tables only, no raw backup).
-- opts.resolve_source / opts.suwayomi_fallback as for Backup.toLibrary.
function CI.prepare(http, source, opts)
    opts = opts or {}
    local parsed = CI.load(http, source)
    if parsed.backup then
        local Backup = load_backup_module()
        local converted = Backup.toLibrary(parsed.backup, { resolve_source = opts.resolve_source,
            suwayomi_fallback = opts.suwayomi_fallback,
            -- As a restore does: manga from sources this device lacks stay
            -- (as "mihon:<id>") so they can be migrated later.
            keep_unresolved = true })
        -- Only what the restore path needs; root_unknown_hex would carry the
        -- (private) preferences around, so it is dropped.
        parsed.restored = { library = converted.library, categories = converted.categories,
            unknown_sources = converted.unknown_sources, stats = converted.stats }
        parsed.backup = nil
    end
    return parsed
end

-- ------------------------------------------------------------ summarizing
local function catalog_index(app)
    local by_id = {}
    local ok, list = pcall(function() return app.extensions:catalog() end)
    for _, item in ipairs(ok and list or {}) do by_id[item.id] = item end
    return by_id
end

--- Catalog source ids that applying `parsed` enables: listed in the config,
-- or used by restored manga, and not active yet.
function CI.sourcesToEnable(app, parsed)
    local catalog = catalog_index(app)
    local enabled = app.settings:readSetting("enabled_catalog") or {}
    local want, unknown, seen = {}, {}, {}
    local function add(id, explicit)
        if seen[id] then return end
        seen[id] = true
        if app.sources[id] or enabled[id] then return end
        if catalog[id] then want[#want + 1] = id
        elseif explicit then unknown[#unknown + 1] = id end
    end
    for _, id in ipairs(parsed.config and parsed.config.enabled_sources or {}) do add(id, true) end
    local restored = parsed.restored and parsed.restored.library or {}
    for _, key in ipairs(sorted_keys(restored)) do
        local entry = restored[key]
        if type(entry) == "table" and type(entry.source) == "string" then add(entry.source, false) end
    end
    table.sort(want)
    return want, unknown, catalog
end

--- Human-readable list of what apply() changes. Never contains a secret.
function CI.summary(app, parsed)
    local lines, warnings = {}, {}
    for _, w in ipairs(parsed.warnings or {}) do warnings[#warnings + 1] = w end
    local c = parsed.config or {}
    if c.syncyomi then
        local cur = app.settings:readSetting("syncyomi") or {}
        local url = c.syncyomi.url or cur.url
        local parts = { "SyncYomi: " .. (url and CI.displayUrl(url) or "(server not set)") }
        if c.syncyomi.api_key then parts[#parts + 1] = " (API key " .. CI.MASK .. ")" end
        if url and url:match("^http://") then parts[#parts + 1] = " · plain HTTP" end
        lines[#lines + 1] = table.concat(parts)
    end
    if c.trackers then
        for _, id in ipairs(CI.TRACKER_ORDER) do
            local t = c.trackers[id]
            if t then
                local line = CI.TRACKER_NAMES[id] .. ": logged in"
                if t.username then line = line .. " as " .. tostring(t.username) end
                if t.expires then line = line .. " (token valid until " .. os.date("%Y-%m-%d", t.expires) .. ")" end
                if (id == "mal" or id == "shikimori") and parsed.kind == "backup" and not t.client_id then
                    line = line .. "; log in again here when it expires"
                end
                lines[#lines + 1] = line
            end
        end
    end
    if c.extension_repos then
        local have = {}
        for _, u in ipairs(app.settings:readSetting("extension_repos") or {}) do have[u] = true end
        local new = {}
        for _, u in ipairs(c.extension_repos) do
            if not have[u] then new[#new + 1] = host_of(u) or u end
        end
        if #new > 0 then lines[#lines + 1] = "Extension repositories: add " .. #new .. " (" .. table.concat(new, ", ") .. ")" end
    end
    if c.suwayomi then
        local line = "Suwayomi server: " .. CI.displayUrl(c.suwayomi.url)
        if c.suwayomi.username or c.suwayomi.password then line = line .. " (login " .. CI.MASK .. ")" end
        lines[#lines + 1] = line
    end
    if c.prefs then
        local keys = sorted_keys(c.prefs)
        local shown = {}
        for i = 1, math.min(#keys, 6) do shown[i] = keys[i] end
        lines[#lines + 1] = "Settings: " .. #keys .. " (" .. table.concat(shown, ", ") .. (#keys > 6 and ", …" or "") .. ")"
    end
    local r = parsed.restored
    if r then
        local n, new, read = 0, 0, 0
        for key, entry in pairs(r.library or {}) do
            n = n + 1
            if not app.library[key] then new = new + 1 end
            for _, v in pairs(type(entry) == "table" and entry.read or {}) do if v then read = read + 1 end end
        end
        local cats = #(r.categories or {})
        lines[#lines + 1] = string.format("Library: %d manga (%d new), %d categor%s, %d chapters read",
            n, new, cats, cats == 1 and "y" or "ies", read)
        local unknown = 0
        for _, u in pairs(r.unknown_sources or {}) do unknown = unknown + (type(u) == "table" and (u.count or 1) or 1) end
        if unknown > 0 then
            warnings[#warnings + 1] = unknown .. " manga come from sources not available here; they are kept for migration"
        end
    end
    local enable, unknown_ids, catalog = CI.sourcesToEnable(app, parsed)
    if #enable > 0 then
        local names = {}
        for i, id in ipairs(enable) do names[i] = catalog[id] and catalog[id].name or id end
        lines[#lines + 1] = "Enable sources: " .. table.concat(names, ", ")
    end
    for _, id in ipairs(unknown_ids) do warnings[#warnings + 1] = "Unknown source id ignored: " .. id end
    return { lines = lines, warnings = warnings, changes = #lines }
end

--- Summary as one block of text for a dialog.
function CI.summaryText(summary)
    local out = {}
    if #summary.lines == 0 then out[1] = "Nothing to import." end
    for _, l in ipairs(summary.lines) do out[#out + 1] = "• " .. l end
    if #summary.warnings > 0 then
        out[#out + 1] = ""
        out[#out + 1] = "Notes:"
        for _, w in ipairs(summary.warnings) do out[#out + 1] = "– " .. w end
    end
    return table.concat(out, "\n")
end

-- ----------------------------------------------------------------- apply
--- Apply a prepared import to the app. opts.merge(restored) -> added, updated
-- restores the library (ui/backup.lua BackupScreen:merge). Returns a list of
-- report lines (no secrets).
function CI.apply(app, parsed, opts)
    opts = opts or {}
    local settings = app.settings
    local c = parsed.config or {}
    local report = {}
    local reload = false
    if c.syncyomi then
        local cur = settings:readSetting("syncyomi") or {}
        local cfg = {}
        for k, v in pairs(cur) do cfg[k] = v end
        cfg.url = c.syncyomi.url or cur.url
        cfg.api_key = c.syncyomi.api_key or cur.api_key
        if cfg.url ~= cur.url or cfg.api_key ~= cur.api_key then
            -- Cursor/ETag belong to the old server or key: start over (the
            -- first sync merges both sides), keep this device's id.
            local state = settings:readSetting("sync_state") or {}
            settings:saveSetting("sync_state", { device_id = state.device_id })
        end
        settings:saveSetting("syncyomi", cfg)
        report[#report + 1] = "SyncYomi server set" .. (cfg.api_key and " with API key" or "")
    end
    if c.trackers then
        local creds = settings:readSetting("trackers") or {}
        local names = {}
        for _, id in ipairs(CI.TRACKER_ORDER) do
            if c.trackers[id] then creds[id] = c.trackers[id]; names[#names + 1] = CI.TRACKER_NAMES[id] end
        end
        settings:saveSetting("trackers", creds)
        report[#report + 1] = "Logged in: " .. table.concat(names, ", ")
    end
    if c.extension_repos then
        local added = 0
        for _, url in ipairs(c.extension_repos) do
            if app.extensions and app.extensions.addRepo then
                local before = #(settings:readSetting("extension_repos") or {})
                if app.extensions:addRepo(url) and #(settings:readSetting("extension_repos") or {}) > before then
                    added = added + 1
                end
            else
                local repos = settings:readSetting("extension_repos") or {}
                local have = false
                for _, u in ipairs(repos) do if u == url then have = true end end
                if not have then repos[#repos + 1] = url; added = added + 1 end
                settings:saveSetting("extension_repos", repos)
            end
        end
        report[#report + 1] = "Extension repositories added: " .. added
    end
    if c.suwayomi then
        local cur = settings:readSetting("suwayomi") or {}
        if cur.url ~= c.suwayomi.url then
            settings:delSetting("suwayomi_sources"); settings:delSetting("suwayomi_extensions")
            package.loaded["mangalibrary.suwayomi_extensions_all"] = nil
        end
        settings:saveSetting("suwayomi", c.suwayomi)
        reload = true
        report[#report + 1] = "Suwayomi server set (Browse → Extensions → Suwayomi server → Test connection loads its sources)"
    end
    if c.prefs then
        for k, v in pairs(c.prefs) do app.prefs[k] = v end
        settings:saveSetting("prefs", app.prefs)
        report[#report + 1] = "Settings changed: " .. #sorted_keys(c.prefs)
    end
    -- Sources first is not needed: restored entries keep their source ids.
    local enable, _, catalog = CI.sourcesToEnable(app, parsed)
    if parsed.restored and opts.merge then
        local added, updated = opts.merge(parsed.restored)
        report[#report + 1] = string.format("Library: added %d manga, merged %d existing", added or 0, updated or 0)
    end
    if #enable > 0 then
        local enabled = settings:readSetting("enabled_catalog") or {}
        local names = {}
        for i, id in ipairs(enable) do enabled[id] = true; names[i] = catalog[id] and catalog[id].name or id end
        settings:saveSetting("enabled_catalog", enabled)
        reload = true
        report[#report + 1] = "Enabled sources: " .. table.concat(names, ", ")
    end
    if reload and app.loadSources then app:loadSources() end
    if app.extensions and app.extensions.invalidate then app.extensions:invalidate() end
    if app.save then app:save() end
    return report
end

-- ----------------------------------------------------------------- export
--- Our JSON format from the current settings. CONTAINS SECRETS.
function CI.exportTable(app)
    local s = app.settings
    local doc = { mangalibrary_config = CI.VERSION, exported_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        _warning = "Contains your SyncYomi API key and tracker logins. Keep it private; delete it after importing." }
    local sync = s:readSetting("syncyomi")
    if type(sync) == "table" and (sync.url or sync.api_key) then
        doc.syncyomi = { url = sync.url, api_key = sync.api_key }
    end
    local trackers = {}
    for id, creds in pairs(s:readSetting("trackers") or {}) do
        if CI.TRACKER_NAMES[id] and type(creds) == "table" and creds.token then
            local out = {}
            for field, v in pairs(creds) do if TRACKER_FIELDS[field] then out[field] = v end end
            trackers[id] = out
        end
    end
    if next(trackers) then doc.trackers = trackers end
    local repos = {}
    for _, u in ipairs(s:readSetting("extension_repos") or {}) do if type(u) == "string" then repos[#repos + 1] = u end end
    if #repos > 0 then doc.extension_repos = repos end
    local suwa = s:readSetting("suwayomi")
    if type(suwa) == "table" and suwa.url then
        doc.suwayomi = { url = suwa.url, username = suwa.username, password = suwa.password, auth_mode = suwa.auth_mode,
            avif_proxy = suwa.avif_proxy }
    end
    local enabled = {}
    for id, on in pairs(s:readSetting("enabled_catalog") or {}) do if on then enabled[#enabled + 1] = id end end
    table.sort(enabled)
    if #enabled > 0 then doc.enabled_sources = enabled end
    local prefs = {}
    for k, v in pairs(app.prefs or {}) do
        if CI.PREFS[k] and CI.PREFS[k](v) then prefs[k] = v end
    end
    if next(prefs) then doc.prefs = prefs end
    return doc
end

local KEY_ORDER = { "mangalibrary_config", "exported_at", "_warning", "syncyomi", "url", "api_key", "trackers",
    "token", "refresh_token", "expires", "username", "user_id", "extension_repos", "suwayomi", "enabled_sources", "prefs" }

function CI.export(app)
    return json.encode(CI.exportTable(app), { indent = true, keyorder = KEY_ORDER })
end

--- Write the export to `path` (atomically). Returns path.
function CI.writeExport(app, path)
    local data = CI.export(app)
    local tmp = path .. ".tmp"
    local f, err = io.open(tmp, "wb")
    if not f then error("Cannot write " .. path .. ": " .. tostring(err), 0) end
    f:write(data, "\n")
    f:close()
    local ok, rerr = os.rename(tmp, path)
    if not ok then os.remove(tmp); error("Cannot write " .. path .. ": " .. tostring(rerr), 0) end
    return path
end

-- ------------------------------------------------------------ local files
--- Candidate files in `dirs` (plus CI.DEFAULT_PATHS): our JSON
-- (mangalibrary-config*.json), link files (mangalibrary-config*.txt) and
-- Mihon backups. Newest first.
function CI.findFiles(dirs)
    local lfs = require("libs/libkoreader-lfs")
    local files, seen = {}, {}
    local function add(path, name)
        if seen[path] then return end
        local attr = lfs.attributes(path)
        if not attr or attr.mode ~= "file" then return end
        seen[path] = true
        local kind = name:match("%.json$") and "settings" or name:match("%.txt$") and "link" or "backup"
        files[#files + 1] = { path = path, name = name, time = attr.modification or 0, size = attr.size or 0, kind = kind }
    end
    for _, p in ipairs(CI.DEFAULT_PATHS) do add(p, p:match("([^/]+)$")) end
    for _, dir in ipairs(dirs or {}) do
        if dir and lfs.attributes(dir, "mode") == "directory" then
            for name in lfs.dir(dir) do
                local lower = name:lower()
                if (lower:match("^mangalibrary%-config.*%.json$") or lower:match("^mangalibrary%-config.*%.txt$")
                    or lower:match("%.tachibk$") or lower:match("%.proto%.gz$")) and lower:sub(-4) ~= ".tmp" then
                    add(dir .. "/" .. name, name)
                end
            end
        end
    end
    table.sort(files, function(a, b) return a.time > b.time end)
    return files
end

CI.SECRET_FIELDS = SECRET_FIELDS
return CI
