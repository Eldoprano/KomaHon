-- "Send logs": the end of KOReader's crash.log plus device facts, with secrets
-- removed, uploaded to the developer's server. The server answers with a short
-- code (KH-7Q4M) that the user passes on; only the server owner can read it.
--
--   local LR = dofile(HERE .. "logreport.lua")
--   local url = LR.url(app)                 -- nil when this build has no log server
--   local report = LR.collect(app)          -- { app, version, device, info, log }, already redacted
--   local res = LR.upload(http, report, url) -- { code = "KH-7Q4M", expires = "..." }
--
-- Redaction reuses what configimport.lua knows about secrets: every value
-- CI.exportTable(app) would put in a settings export (SyncYomi API key,
-- tracker tokens, Suwayomi login) is replaced by CI.MASK wherever it appears,
-- then generic patterns catch headers, cookies, query tokens and URL logins.
-- LR.scrub then removes personal data: manga titles and ids, file names,
-- URL paths, the user's own server names, usernames, emails, IP and MAC
-- addresses (see "personal data" below).
-- No UI widgets are loaded (testable with plain LuaJIT + the KOReader runtime).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local json = require("dkjson")
local CI = dofile(HERE .. "configimport.lua")

local LR = {}
LR.MAX_LOG = 512 * 1024
LR.KEEP_DAYS = 30
LR.MASK = CI.MASK

-- ------------------------------------------------------------- config
--- buildconfig.lua, overridden by buildconfig.local.lua when present.
function LR.buildConfig()
    local cfg = {}
    for _, name in ipairs({ "buildconfig.lua", "buildconfig.local.lua" }) do
        local ok, t = pcall(dofile, HERE .. name)
        if ok and type(t) == "table" then for k, v in pairs(t) do cfg[k] = v end end
    end
    return cfg
end

local function https_url(v)
    return type(v) == "string" and v:match("^https://[^%s/]+%.[^%s]+$") and v or nil
end

--- Upload address: $MANGA_LIBRARY_LOG_URL, then the `log_url` setting, then
-- the build config. nil when none is set.
function LR.url(app)
    return https_url(os.getenv("MANGA_LIBRARY_LOG_URL"))
        or https_url(app and app.settings and app.settings:readSetting("log_url"))
        or https_url(LR.buildConfig().log_url)
end

-- ------------------------------------------------------------- reading
--- Last `max` bytes of a file, starting at a line boundary. nil when missing.
function LR.tail(path, max)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end") or 0
    local start = math.max(0, size - max)
    f:seek("set", start)
    local data = f:read("*a") or ""
    f:close()
    if start > 0 then
        local nl = data:find("\n", 1, true)
        if nl and nl < #data then data = data:sub(nl + 1) end
        data = "[… " .. start .. " earlier bytes not sent …]\n" .. data
    end
    return data, size
end

local function read_all(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

--- crash.log locations, most likely first.
function LR.logPaths()
    local paths = {}
    local ok, DataStorage = pcall(require, "datastorage")
    if ok then paths[#paths + 1] = DataStorage:getDataDir() .. "/crash.log" end
    paths[#paths + 1] = "./crash.log"
    return paths
end

--- Plugin revision: revision.txt is filled in by `git archive` (export-subst)
-- and by tools/package_manga.py; a checkout asks git.
function LR.revision()
    local rev = (read_all(HERE .. "revision.txt") or ""):match("^%s*(.-)%s*$")
    if rev ~= "" and not rev:find("$Format", 1, true) then return rev end
    local p = io.popen("git -C '" .. HERE:gsub("'", "") .. "' log -1 --format='%h %cs' 2>/dev/null")
    if p then
        local out = (p:read("*a") or ""):match("^%s*(.-)%s*$")
        p:close()
        if out ~= "" then
            local q = io.popen("git -C '" .. HERE:gsub("'", "") .. "' status --porcelain -- . 2>/dev/null")
            local dirty = q and q:read("*a") or ""
            if q then q:close() end
            return out .. (dirty ~= "" and " +changes" or "")
        end
    end
    return "unknown"
end

-- ------------------------------------------------------------ redaction
-- Values from a settings export that are secrets. Usernames are not: masking
-- a tracker name like "reader" would hide half of KOReader's log lines.
local SECRET_FIELDS = { api_key = true, token = true, refresh_token = true, client_secret = true, client_id = true,
    password = true }

local function b64(s)
    local ok, mime = pcall(require, "mime")
    if ok and mime.b64 then return (mime.b64(s)) end
    return nil
end

--- Every secret string the app holds, longest first.
function LR.secrets(app)
    local found, list = {}, {}
    local function add(v)
        if type(v) == "string" and #v >= 4 and not found[v] then found[v] = true; list[#list + 1] = v end
    end
    local function walk(t, depth)
        if depth > 4 then return end
        for k, v in pairs(t) do
            if type(v) == "table" then walk(v, depth + 1)
            elseif SECRET_FIELDS[k] then add(v) end
        end
    end
    local ok, doc = pcall(CI.exportTable, app)
    if ok and type(doc) == "table" then walk(doc, 0) end
    -- Raw settings too, in case a field is not part of the export.
    for _, key in ipairs({ "syncyomi", "trackers", "suwayomi" }) do
        local v = app.settings and app.settings:readSetting(key)
        if type(v) == "table" then walk(v, 0) end
    end
    local suwa = app.settings and app.settings:readSetting("suwayomi")
    if type(suwa) == "table" and suwa.username and suwa.password then
        add(b64(suwa.username .. ":" .. suwa.password))   -- HTTP Basic auth header value
    end
    for _, v in ipairs({ unpack(list) }) do
        -- As it appears in a query string (upper- and lower-case hex).
        add((v:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end)))
        add((v:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02x", c:byte()) end)))
    end
    table.sort(list, function(a, b) return #a > #b end)
    return list
end

-- "token" -> "[tT][oO][kK][eE][nN]"
local function ci(word)
    return (word:gsub("%a", function(c) return "[" .. c:lower() .. c:upper() .. "]" end))
end

local function replace_plain(text, needle, by)
    local out, pos = {}, 1
    while true do
        local s, e = text:find(needle, pos, true)
        if not s then break end
        out[#out + 1] = text:sub(pos, s - 1)
        out[#out + 1] = by
        pos = e + 1
    end
    if pos == 1 then return text end
    out[#out + 1] = text:sub(pos)
    return table.concat(out)
end

local HEADER_NAMES = { "authorization", "proxy-authorization", "cookie", "set-cookie", "x-api-key", "x-auth-token",
    "x-csrf-token", "x-xsrf-token" }
local QUERY_NAMES = { "token", "access_token", "refresh_token", "id_token", "api_key", "apikey", "key", "password",
    "passwd", "pass", "secret", "client_secret", "code", "sig", "signature", "auth", "session", "sid" }
local FIELD_NAMES = { "api_key", "apikey", "token", "access_token", "refresh_token", "client_secret", "password",
    "passwd", "cookie", "authorization", "secret", "session" }

--- `text` with every secret replaced by the mask.
function LR.redact(text, secrets)
    local M = LR.MASK
    for _, s in ipairs(secrets or {}) do text = replace_plain(text, s, M) end
    -- Header lines (also inside dumped tables: ["Authorization"] = "...").
    for _, name in ipairs(HEADER_NAMES) do
        local p = ci(name):gsub("%-", "%%-")
        text = text:gsub("(" .. p .. "[\"'%]]*%s*[:=]%s*)[^\r\n]+", "%1" .. M)
    end
    text = text:gsub("(" .. ci("bearer") .. "%s+)[%w%-%._~%+/=]+", "%1" .. M)
    -- Query strings: ?token=...&key=...
    for _, name in ipairs(QUERY_NAMES) do
        text = text:gsub("([%?&]" .. ci(name) .. "=)[^&%s\"'#<>]+", "%1" .. M)
    end
    -- key = "value" / "key": "value" (Lua dumps, JSON)
    for _, name in ipairs(FIELD_NAMES) do
        text = text:gsub("([\"'%[]?" .. ci(name) .. "[\"'%]]?%s*[:=]%s*[\"'])[^\"'\r\n]+", "%1" .. M)
    end
    -- https://user:password@host
    text = text:gsub("(%a[%w+.-]*://[^/%s:@]+:)[^@/%s]+@", "%1" .. M .. "@")
    -- JWTs
    text = text:gsub("eyJ[%w_%-]+%.[%w_%-]+%.[%w_%-]+", M)
    return text
end

-- ------------------------------------------------------------ personal data
-- Secrets are gone after LR.redact; this removes what says who the reader is
-- or what they read, and keeps what explains a problem (hosts, errors,
-- tracebacks, sources): manga titles and ids become "[mangadex manga 3]",
-- files under user storage "[file].cbz", URL paths "https://host/…", the
-- user's own servers "[suwayomi-server]", plus usernames, emails, IPs, MACs.

local function escape(s) return (s:gsub("%p", "%%%0")) end

local function host_of(url) return type(url) == "string" and url:match("^%a+://([^/:?#%s]+)") or nil end

--- What LR.scrub replaces, from the app's library, queue and settings.
function LR.privacy(app)
    local ctx = { names = {}, hosts = {}, users = {}, roots = {} }
    local seen = {}
    -- Short titles ("Gate") only as whole words; ids only when long enough
    -- not to match ordinary numbers in the log.
    local function name(v, placeholder, is_id)
        if type(v) ~= "string" or seen[v] then return end
        if is_id and (#v < 8 or (#v < 12 and v:match("^%d+$"))) then return end
        if not is_id and #v < 3 then return end
        seen[v] = true
        ctx.names[#ctx.names + 1] = { v, placeholder, not is_id and #v < 8 }
    end
    local keys = {}
    for key in pairs(app.library or {}) do keys[#keys + 1] = key end
    table.sort(keys)
    for i, key in ipairs(keys) do
        local entry = app.library[key]
        local m = type(entry) == "table" and (entry.manga or entry) or {}
        local label = "[" .. tostring(entry.source or "?") .. " manga " .. i .. "]"
        name(m.title, label); name(entry.title, label)
        name(tostring(m.id or ""), label, true); name(m.url, label, true)
        for _, t in ipairs(type(m.alt_titles) == "table" and m.alt_titles or {}) do name(t, label) end
    end
    local n = #keys
    for _, item in ipairs(app.queue and app.queue.items or {}) do
        local m = item.manga or {}
        if type(m.title) == "string" and not seen[m.title] then
            n = n + 1
            local label = "[" .. tostring(item.source_id or "?") .. " manga " .. n .. "]"
            name(m.title, label); name(tostring(m.id or ""), label, true)
        end
        local c = item.chapter or {}
        if type(c.title) == "string" and #c.title > 12 then name(c.title, "[chapter]") end
    end
    -- Longest first, so a title is not half-replaced by a shorter one.
    table.sort(ctx.names, function(a, b) return #a[1] > #b[1] end)

    local settings = app.settings
    local function read(k) local v = settings and settings:readSetting(k); return type(v) == "table" and v or {} end
    local function host(url, label)
        local h = host_of(url)
        if h and not ctx.hosts[h] then ctx.hosts[h] = label end
    end
    host(read("syncyomi").url, "[syncyomi-server]")
    host(read("suwayomi").url, "[suwayomi-server]")
    -- Lua extension servers of older versions: the setting may still be
    -- there, and old log lines name the hosts.
    for _, u in ipairs(settings and settings:readSetting("extension_repos") or {}) do
        local h = host_of(u)
        -- Well-known public hosts stay readable.
        if h and not h:match("github%.io$") and not h:match("githubusercontent%.com$") and h ~= "github.com" then
            host(u, "[extension-server]")
        end
    end
    local function user(v) if type(v) == "string" and #v >= 3 then ctx.users[#ctx.users + 1] = v end end
    for _, creds in pairs(read("trackers")) do
        if type(creds) == "table" then user(creds.username); user(creds.user_name); user(creds.email) end
    end
    user(read("suwayomi").username)

    local okdir, dir = pcall(app.downloadDir, app)
    if okdir and type(dir) == "string" and #dir > 1 then ctx.roots[#ctx.roots + 1] = (dir:gsub("/+$", "")) end
    for _, r in ipairs({ "/mnt/onboard", "/mnt/sd", "/mnt/us", "/mnt/ext1", "/mnt/ext2", "/sdcard", "/storage/emulated/0" }) do
        ctx.roots[#ctx.roots + 1] = r
    end
    table.sort(ctx.roots, function(a, b) return #a > #b end)
    ctx.home = os.getenv("HOME")
    return ctx
end

-- root/rest-of-path -> root/[file].ext, unless the first part is a system
-- folder (".adds", ".kobo": KOReader and the plugin, needed for tracebacks).
local function mask_paths(text, root)
    local out, pos = {}, 1
    local needle = root .. "/"
    while true do
        local s = text:find(needle, pos, true)
        if not s then break end
        local start = s + #needle
        local line_end = text:find("[\r\n]", start) or (#text + 1)
        out[#out + 1] = text:sub(pos, start - 1)
        if text:sub(start, start) == "." or text:sub(start, start) == "[" then
            pos = start
        else
            local rest = text:sub(start, line_end - 1)
            -- The path ends after the first file extension, else at a quote or the line end.
            local e = rest:find("%.%a%w?%w?%w?%f[^%w]")
            local stop, ext
            if e then
                stop = rest:find("%f[^%w]", e + 1) or (#rest + 1)
                ext = rest:sub(e, stop - 1)
            else
                stop = rest:find("[\"'<>|]") or rest:find("%s%s") or (#rest + 1)
                ext = ""
            end
            out[#out + 1] = "[file]" .. ext
            pos = start + stop - 1
        end
    end
    if pos == 1 then return text end
    out[#out + 1] = text:sub(pos)
    return table.concat(out)
end

--- `text` without personal data (see LR.privacy). Run after LR.redact.
function LR.scrub(text, ctx)
    ctx = ctx or { names = {}, hosts = {}, users = {}, roots = {} }
    -- URLs: keep scheme and host, drop path and query (slugs, searches, ids).
    text = text:gsub("(%a[%w+.-]*://)([^/%s\"'<>]+)(/?[^%s\"'<>]*)", function(scheme, host, rest)
        host = host:gsub("^.*@", "[login]@")
        if rest == "" or rest == "/" then return scheme .. host .. rest end
        return scheme .. host .. "/…"
    end)
    for h, label in pairs(ctx.hosts) do text = replace_plain(text, h, label) end
    for _, root in ipairs(ctx.roots) do text = mask_paths(text, root) end
    if ctx.home and #ctx.home > 1 then text = replace_plain(text, ctx.home, "~") end
    for _, pair in ipairs(ctx.names) do
        if pair[3] then text = text:gsub("%f[%w]" .. escape(pair[1]) .. "%f[^%w]", (pair[2]:gsub("%%", "%%%%")))
        else text = replace_plain(text, pair[1], pair[2]) end
    end
    for _, u in ipairs(ctx.users) do text = text:gsub("%f[%w]" .. escape(u) .. "%f[^%w]", "[user]") end
    text = text:gsub("[%w%.%%%+%-_]+@[%w%-]+%.[%w%.%-]*%a", "[email]")
    -- IPv4 (127.0.0.1 and 0.0.0.0 are kept: they say "local", not who).
    text = text:gsub("%f[%d]%d%d?%d?%.%d%d?%d?%.%d%d?%d?%.%d%d?%d?%f[^%d%.]", function(ip)
        if ip == "127.0.0.1" or ip == "0.0.0.0" then return ip end
        return "[ip]"
    end)
    -- IPv6 and MAC addresses; times like 10:00:01 have too few colons.
    text = text:gsub("[%x:][%x:]+", function(s)
        local colons = select(2, s:gsub(":", ""))
        if s:find("::", 1, true) and colons >= 2 and #s >= 6 then return "[address]" end
        if colons >= 5 and s:match("^%x%x?:") then return "[address]" end
        return nil
    end)
    return text
end

-- ------------------------------------------------------------ device facts
local function kb(n) return n and math.floor(n / 1024) or nil end

function LR.info(app)
    local info = { plugin_version = app.VERSION, revision = LR.revision(), time = os.date("!%Y-%m-%dT%H:%M:%SZ") }
    local ok, Version = pcall(require, "version")
    if ok then info.koreader = Version:getCurrentRevision() end
    local okd, Device = pcall(require, "device")
    if okd then
        info.device = Device.model
        for _, p in ipairs({ "Kobo", "Kindle", "PocketBook", "Android", "Remarkable", "Cervantes", "SDL" }) do
            local is = Device["is" .. p]
            if is and is(Device) then info.platform = p:lower(); break end
        end
        if Device.screen then
            local okw, w = pcall(Device.screen.getWidth, Device.screen)
            local okh, h = pcall(Device.screen.getHeight, Device.screen)
            if okw and okh then info.screen = w .. "x" .. h end
        end
    end
    local util = require("util")
    local avail, total = util.calcFreeMem()
    info.mem_available_kb, info.mem_total_kb = kb(avail), kb(total)
    local status = read_all("/proc/self/status") or ""
    info.koreader_rss_kb = tonumber(status:match("VmRSS:%s*(%d+)"))
    local function disk(path)
        if not path then return nil end
        local d = util.diskUsage(path)
        if not d.total then return nil end
        return { free_mb = math.floor(d.available / 1048576), total_mb = math.floor(d.total / 1048576) }
    end
    local okdir, dir = pcall(app.downloadDir, app)
    info.storage = disk(okdir and dir or nil)
    local okds, DataStorage = pcall(require, "datastorage")
    if okds then info.storage_settings = disk(DataStorage:getDataDir()) end
    local n = 0
    for _ in pairs(app.library or {}) do n = n + 1 end
    info.library = n
    -- Download queue: counts by status, then the latest errors.
    local counts, errors = {}, {}
    for _, item in ipairs(app.queue and app.queue.items or {}) do
        local s = tostring(item.status)
        counts[s] = (counts[s] or 0) + 1
        if item.status == "failed" or item.error then
            errors[#errors + 1] = string.format("%s · %s · %s: %s", tostring(item.source_id),
                tostring(item.manga and item.manga.title or "?"):sub(1, 60),
                tostring(item.chapter and (item.chapter.title or item.chapter.number) or "?"):sub(1, 40),
                tostring(item.error or item.message or ""):sub(1, 200))
        end
    end
    while #errors > 20 do table.remove(errors, 1) end
    info.queue = counts
    info.queue_errors = errors
    local src = {}
    for id, err in pairs(app.source_errors or {}) do src[#src + 1] = tostring(id) .. ": " .. tostring(err):sub(1, 200) end
    table.sort(src)
    while #src > 20 do table.remove(src) end
    if #src > 0 then info.source_errors = src end

    -- What the user saw and what failed in the background, newest last.
    local function stamp(t) return os.date("!%H:%M:%S", t or 0) end
    local seen_msgs = {}
    for _, m in ipairs(app.recent_messages or {}) do seen_msgs[#seen_msgs + 1] = stamp(m.time) .. " " .. m.text end
    if #seen_msgs > 0 then info.recent_messages = seen_msgs end
    local jobs = {}
    for _, j in ipairs(package.loaded["mangalibrary.async_errors"] or {}) do jobs[#jobs + 1] = stamp(j.time) .. " " .. j.error end
    if #jobs > 0 then info.recent_job_errors = jobs end
    if app.async then info.jobs = { running = app.async.running, waiting = #(app.async.waiting or {}) } end

    -- State, as flags and counts: no names, addresses or keys.
    local s = app.settings
    local function has(k) local v = s and s:readSetting(k); return type(v) == "table" and next(v) ~= nil end
    local trackers = {}
    for id, creds in pairs(s and s:readSetting("trackers") or {}) do
        if type(creds) == "table" and creds.token then trackers[#trackers + 1] = id end
    end
    table.sort(trackers)
    info.services = {
        syncyomi = has("syncyomi") and (s:readSetting("syncyomi").api_key ~= nil) or false,
        -- "own": the reader's server; "komahon": the default KomaHon server.
        suwayomi = has("suwayomi") and "own"
            or (dofile(HERE .. "suwayomi.lua").defaultUrl() and "komahon" or false),
        trackers = trackers,
        last_sync = s and s:readSetting("last_sync") and os.date("!%Y-%m-%dT%H:%M:%SZ", s:readSetting("last_sync")) or nil,
        syncing = app.syncing and true or false,
    }
    local sources = {}
    for id in pairs(app.sources or {}) do sources[#sources + 1] = tostring(id) end
    table.sort(sources)
    info.sources = sources
    local prefs = {}
    for k, v in pairs(app.prefs or {}) do
        local t = type(v)
        if t == "boolean" or t == "number" or (t == "string" and #v <= 24 and not v:find("[/@:]")) then prefs[k] = v end
    end
    info.prefs = prefs
    local screens = {}
    for _, screen in ipairs(app.stack or {}) do screens[#screens + 1] = tostring(screen.name or "?") end
    info.screens = screens
    return info
end

-- ------------------------------------------------------------ report
--- Everything that would be sent, already redacted.
function LR.collect(app, opts)
    opts = opts or {}
    local log, size, path
    for _, p in ipairs(opts.paths or LR.logPaths()) do
        log, size = LR.tail(p, opts.max or LR.MAX_LOG)
        if log then path = p; break end
    end
    local info = LR.info(app)
    info.log_file = path and path:match("([^/]+)$") or "none"
    info.log_file_bytes = size
    local secrets = LR.secrets(app)
    local ctx = LR.privacy(app)
    log = LR.scrub(LR.redact(log or "(no crash.log found)\n", secrets), ctx)
    -- Info strings (queue errors, messages) can quote URLs, titles, tokens too.
    local decoded = {}
    for k, v in pairs(info) do
        local text = LR.scrub(LR.redact(json.encode({ v }), secrets), ctx)
        local ok, val = pcall(json.decode, text)
        decoded[k] = ok and type(val) == "table" and val[1] or "(removed)"
    end
    return {
        app = "komahon",
        version = (app.VERSION or "?") .. " " .. info.revision,
        device = tostring(info.device or "unknown"),
        info = decoded,
        log = log,
    }
end

--- Upload a collected report. Returns { code, expires }. Raises a short
-- user-facing message on failure.
function LR.upload(http, report, url)
    assert(https_url(url), "No log server is set up in this build")
    local raw = http:request({
        url = url, method = "POST",
        headers = { ["Content-Type"] = "application/json", Accept = "application/json" },
        body = json.encode(report), max_bytes = 64 * 1024, timeout = 90,
        ok_codes = { 200, 400, 411, 413, 429, 503, 507 }, full = true,
        user_agent = "KomaHon/" .. tostring(report.version):gsub("%s.*", ""),
    })
    local res = json.decode(raw.body or "")
    if raw.code ~= 200 then
        local msg = type(res) == "table" and res.message or nil
        error("The server refused the log (" .. tostring(raw.code) .. ")" .. (msg and (": " .. tostring(msg)) or ""), 0)
    end
    assert(type(res) == "table" and type(res.code) == "string" and res.code:match("^KH%-%w%w%w%w$"),
        "The server sent an unexpected answer")
    return { code = res.code, expires = res.expires }
end

return LR
