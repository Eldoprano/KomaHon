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
    log = LR.redact(log or "(no crash.log found)\n", secrets)
    -- Info strings (queue errors, source errors) can quote URLs with tokens too.
    local info_json = LR.redact(json.encode(info), secrets)
    local decoded = json.decode(info_json)
    return {
        app = "komahon",
        version = (app.VERSION or "?") .. " " .. info.revision,
        device = tostring(info.device or "unknown"),
        info = type(decoded) == "table" and decoded or { note = "info could not be encoded" },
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
        ok_codes = { 200, 400, 413, 429, 503, 507 }, full = true,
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
