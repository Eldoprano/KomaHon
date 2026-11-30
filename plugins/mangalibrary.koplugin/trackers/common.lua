-- Shared helpers for tracker adapters (trackers/*.lua). Pure Lua: no UI, no
-- globals, no logging of request headers, tokens, codes or passwords.
-- One shared instance per process, so all trackers see the same clock/RNG
-- hooks (tests stub C.now and C.random_source).
local CACHE_KEY = "mangalibrary.trackers.common"
if package.loaded[CACHE_KEY] then return package.loaded[CACHE_KEY] end
local json = require("dkjson")

local C = {}
C.json = json
C.NULL = json.null
C.USER_AGENT = "KOReader-MangaLibrary/0.3 (KOReader plugin; +https://github.com/koreader/koreader)"

-- Canonical status keys shared by every tracker. Each tracker lists the subset
-- it supports, in display order, in `T.statuses`.
C.STATUS_LABELS = {
    reading = "Reading", completed = "Completed", on_hold = "On hold",
    dropped = "Dropped", plan_to_read = "Plan to read", rereading = "Rereading",
}

function C.statuses(keys, labels)
    local list = {}
    for _, key in ipairs(keys) do
        list[#list + 1] = { key = key, label = (labels and labels[key]) or C.STATUS_LABELS[key] }
    end
    return list
end

function C.has_status(T, key)
    for _, s in ipairs(T.statuses) do if s.key == key then return true end end
    return false
end

-- JSON null arrives as nil, json.null, or a userdata sentinel depending on the decoder.
function C.isnull(v) return v == nil or v == json.null or type(v) == "userdata" end
function C.val(v) if C.isnull(v) then return nil end return v end
function C.str(v)
    v = C.val(v)
    if type(v) == "number" then return C.idstr(v) end
    if type(v) ~= "string" or v == "" then return nil end
    return v
end
function C.num(v)
    v = C.val(v)
    if type(v) == "string" then v = tonumber(v) end
    if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return nil end
    return v
end
function C.int(v)
    v = C.num(v)
    if v == nil then return nil end
    return math.floor(v)
end
-- Positive chapter totals only; 0/nil means unknown.
function C.total(v)
    v = C.int(v)
    if v and v > 0 then return v end
    return nil
end
-- Integer IDs (MangaUpdates IDs exceed 2^31) formatted without exponent.
function C.idstr(v)
    if type(v) == "number" then return string.format("%d", v) end
    return tostring(v)
end
function C.object() return setmetatable({}, { __jsontype = "object" }) end
function C.array(t) return setmetatable(t or {}, { __jsontype = "array" }) end

function C.encode(value) return json.encode(value) end
function C.decode(body)
    if type(body) ~= "string" or not body:find("%S") then return nil end
    local value, _, err = json.decode(body)
    if err or type(value) ~= "table" then return nil, "invalid JSON" end
    return value
end

-- ---------------------------------------------------------------- errors --
-- Only pass through transport messages known to contain no secrets. Server
-- bodies and arbitrary exception strings are never echoed (they may contain
-- tokens, Authorization headers or passwords).
local SAFE = {
    "HTTP %d%d%d from [%w%.%-]+",
    "HTTPS connection or timeout failed; check Wi%-Fi",
    "TLS certificate validation failed; check the Kobo date and Wi%-Fi",
    "Response exceeds size limit",
    "Request time limit reached",
    "KomaHon requires a direct connection; disable KOReader's HTTP proxy",
    "Too many HTTPS redirects",
    "Incomplete HTTP response",
}
function C.safe_error(err)
    local s = tostring(err or "")
    for _, pattern in ipairs(SAFE) do
        local m = s:match(pattern)
        if m then return m end
    end
    return "network request failed"
end
function C.http_code(err)
    return tonumber(tostring(err or ""):match("HTTP (%d%d%d) from "))
end
function C.fail(name, message) error(name .. ": " .. message, 0) end

-- One HTTP call through the plugin transport (`http:request`). Returns
-- decoded JSON (or nil for an empty body), the status code and the raw body.
-- opts: url, method, headers, json (table body), form (table body), body,
-- ok_codes, max_bytes, user_agent, name (error prefix), raw (skip JSON decode)
function C.call(http, opts)
    local name = opts.name or "Tracker"
    local headers = {}
    for k, v in pairs(opts.headers or {}) do headers[k] = v end
    local body = opts.body
    if opts.json ~= nil then
        body = json.encode(opts.json)
        headers["Content-Type"] = headers["Content-Type"] or "application/json"
    elseif opts.form ~= nil then
        body = C.form(opts.form)
        headers["Content-Type"] = "application/x-www-form-urlencoded"
    end
    headers.Accept = headers.Accept or "application/json"
    local req = {
        url = opts.url, method = opts.method or (body and "POST" or "GET"),
        headers = headers, body = body, full = true,
        ok_codes = opts.ok_codes or { 200, 201, 202, 204 },
        max_bytes = opts.max_bytes or 4 * 1024 * 1024,
        -- user_agent = false keeps http.lua's default (browser-like) User-Agent.
        user_agent = opts.user_agent ~= false and (opts.user_agent or C.USER_AGENT) or nil,
    }
    local ok, res = pcall(http.request, http, req)
    if not ok then
        local code = C.http_code(res)
        local message = C.safe_error(res)
        if code == 401 or code == 403 then message = message .. " (log in again)" end
        if code == 429 then message = message .. " (rate limited; retry later)" end
        -- Plain string errors survive subprocess runners; the code stays parseable.
        error(name .. ": " .. message, 0)
    end
    local raw, code = res, 200
    if type(res) == "table" then raw, code = res.body, tonumber(res.code) or 200 end
    if opts.raw then return nil, code, raw end
    local data, err = C.decode(raw)
    if err then C.fail(name, "invalid JSON response (HTTP " .. tostring(code) .. ")") end
    return data, code, raw
end

-- Error string → plain message (for results shown in the UI).
function C.message(err)
    local s = tostring(err or "error")
    -- Strip "file.lua:123: " prefixes from assertion-style errors.
    return (s:gsub("^[^%s:]+%.lua:%d+: ", ""))
end
C.err_code = C.http_code

-- ---------------------------------------------------------------- encoding --
function C.escape(s)
    return (tostring(s):gsub("[^%w%-%._~]", function(c) return string.format("%%%02X", c:byte()) end))
end
function C.form(fields)
    local parts = {}
    for k, v in pairs(fields) do parts[#parts + 1] = C.escape(k) .. "=" .. C.escape(v) end
    table.sort(parts)
    return table.concat(parts, "&")
end
C.query = C.form
function C.unescape(s)
    s = tostring(s):gsub("+", " ")
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end
-- Parameter from a pasted redirect URL (query or fragment), or nil.
function C.url_param(input, key)
    if type(input) ~= "string" then return nil end
    local v = input:match("[?#&]" .. key .. "=([^&#%s]*)")
    if v then return C.unescape(v) end
    return nil
end
function C.trim(s)
    if type(s) ~= "string" then return nil end
    return s:match("^%s*(.-)%s*$")
end
-- Login input may be a plain string or a table from the UI such as
-- { token = text, code = text, verifier = ... }: return the text.
function C.input_text(input, ...)
    if type(input) == "table" then
        for _, key in ipairs({ ... }) do
            if type(input[key]) == "string" and input[key]:find("%S") then return input[key] end
        end
        return nil
    end
    return input
end
-- Client credentials typed into one field as "<client id>:<client secret>".
function C.client_credentials(cfg)
    if type(cfg) ~= "table" then return nil, nil end
    local id = C.trim(cfg.client_id and tostring(cfg.client_id) or nil)
    local secret = C.trim(cfg.client_secret and tostring(cfg.client_secret) or nil)
    if id and not secret then
        local a, b = id:match("^([^:%s]+):([^:%s]+)$")
        if a then id, secret = a, b end
    end
    if id == "" then id = nil end
    if secret == "" then secret = nil end
    return id, secret
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
function C.base64url_decode(s)
    s = s:gsub("%-", "+"):gsub("_", "/")
    s = s .. string.rep("=", (4 - #s % 4) % 4)
    local out, bits, nbits = {}, 0, 0
    for i = 1, #s do
        local c = s:sub(i, i)
        if c == "=" then break end
        local idx = B64:find(c, 1, true)
        if not idx then return nil end
        bits = bits * 64 + (idx - 1)
        nbits = nbits + 6
        if nbits >= 8 then
            nbits = nbits - 8
            local byte = math.floor(bits / 2 ^ nbits)
            out[#out + 1] = string.char(byte)
            bits = bits - byte * 2 ^ nbits
        end
    end
    return table.concat(out)
end
-- `exp` claim of a JWT access token (AniList), or nil. Signature not checked:
-- only used to warn the user before the token runs out.
function C.jwt_exp(token)
    local payload = type(token) == "string" and token:match("^[%w_%-]+%.([%w_%-]+)%.")
    if not payload then return nil end
    local decoded = C.base64url_decode(payload)
    local data = decoded and C.decode(decoded)
    return data and C.int(data.exp) or nil
end

-- Random string from the RFC 7636 unreserved set (PKCE verifier / state).
local UNRESERVED = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
C.random_source = function(n)
    local f = io.open("/dev/urandom", "rb")
    if f then
        local bytes = f:read(n)
        f:close()
        if bytes and #bytes == n then return bytes end
    end
    -- Fallback: weaker, but a PKCE verifier only has to survive minutes.
    math.randomseed(os.time() + math.floor((os.clock() * 1e6) % 1e6))
    local t = {}
    for i = 1, n do t[i] = string.char(math.random(0, 255)) end
    return table.concat(t)
end
function C.random_string(n)
    local bytes = C.random_source(n)
    local out = {}
    for i = 1, n do
        local idx = bytes:byte(i) % #UNRESERVED + 1
        out[i] = UNRESERVED:sub(idx, idx)
    end
    return table.concat(out)
end

-- ------------------------------------------------------------------ dates --
-- Dates are exchanged as local "YYYY-MM-DD" strings; `false` clears a date.
C.now = function() return os.time() end
function C.today() return os.date("%Y-%m-%d", C.now()) end
function C.valid_date(s)
    if type(s) ~= "string" then return false end
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return false end
    m, d = tonumber(m), tonumber(d)
    return m >= 1 and m <= 12 and d >= 1 and d <= 31
end
function C.check_date(name, field, v)
    if v == nil or v == false then return v end
    if not C.valid_date(v) then C.fail(name, field .. " must be YYYY-MM-DD") end
    return v
end
-- First 10 characters of an ISO date/datetime ("2023-05-01T00:00:00Z").
function C.iso_day(v)
    v = C.str(v)
    if not v then return nil end
    local d = v:match("^(%d%d%d%d%-%d%d%-%d%d)")
    return d
end
function C.fuzzy_to_date(f)
    if type(f) ~= "table" then return nil end
    local y, m, d = C.int(f.year), C.int(f.month), C.int(f.day)
    if not (y and m and d) then return nil end
    return string.format("%04d-%02d-%02d", y, m, d)
end

-- ----------------------------------------------------------------- scores --
-- Score formats: { kind = "points", min, max, step, decimals, unit? }
-- or { kind = "choice", options = { { value =, label = }... } }.
-- `0` always means "no score".
function C.points(max, step, unit)
    local decimals = 0
    if step < 1 then decimals = #tostring(step):match("%.(%d+)$") end
    return { kind = "points", min = 0, max = max, step = step, decimals = decimals, unit = unit }
end
-- `step` is set when the option values are evenly spaced (simple UIs loop
-- from max down to min by step); `options` carries the exact values/labels.
function C.choice(options, step)
    return { kind = "choice", min = 0, max = options[#options].value, step = step, options = options }
end

function C.score_options(fmt)
    if fmt.options then return fmt.options end
    local list = {}
    local n = math.floor((fmt.max - fmt.min) / fmt.step + 0.5)
    for i = 0, n do
        local v = fmt.min + i * fmt.step
        v = tonumber(string.format("%." .. fmt.decimals .. "f", v))
        local label
        if v == 0 then label = "-"
        else label = string.format("%." .. fmt.decimals .. "f", v) .. (fmt.unit or "") end
        list[#list + 1] = { value = v, label = label }
    end
    return list
end

-- Validate/snap a user score to the format grid. Raises on nonsense input.
function C.check_score(name, fmt, v)
    if v == nil then return nil end
    v = C.num(v)
    if v == nil or v < fmt.min or v > fmt.max then
        C.fail(name, "score must be between " .. fmt.min .. " and " .. fmt.max)
    end
    if fmt.kind == "choice" then
        for _, o in ipairs(fmt.options) do if o.value == v then return v end end
        C.fail(name, "unsupported score value")
    end
    local snapped = math.floor(v / fmt.step + 0.5) * fmt.step
    return tonumber(string.format("%." .. fmt.decimals .. "f", snapped))
end

function C.score_label(fmt, v)
    if v == nil or v == 0 then return "-" end
    for _, o in ipairs(C.score_options(fmt)) do
        if math.abs(o.value - v) < 1e-9 then return o.label end
    end
    return tostring(v)
end

-- ---------------------------------------------------------------- strings --
function C.strip_html(s)
    s = C.str(s)
    if not s then return nil end
    s = s:gsub("<[bB][rR]%s*/?>", "\n"):gsub("<[^>]+>", "")
    s = s:gsub("&quot;", '"'):gsub("&#0?39;", "'"):gsub("&apos;", "'")
        :gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&nbsp;", " "):gsub("&amp;", "&")
    s = s:gsub("%[/?[%w_]+[^%]]*%]", "") -- Shikimori BBCode
    s = s:gsub("\r", ""):gsub("\n\n\n+", "\n\n")
    return C.trim(s)
end
function C.year(v)
    if type(v) == "number" then return math.floor(v) end
    v = C.str(v)
    return v and tonumber(v:match("^(%d%d%d%d)")) or nil
end

-- Copy only non-secret configuration fields from cfg to a new creds table.
function C.keep(cfg, keys)
    local out = {}
    if type(cfg) == "table" then
        for _, k in ipairs(keys) do if cfg[k] ~= nil then out[k] = cfg[k] end end
    end
    return out
end

-- Token refresh wrapper: refresh proactively when `creds.expires` is near and
-- once more on HTTP 401. `refresh(http, creds)` updates creds in place.
function C.with_auth(T, http, creds, fn)
    if type(creds) ~= "table" or not creds.token then C.fail(T.name, "not logged in") end
    if T.refresh and creds.refresh_token and creds.expires and C.now() + 3600 >= creds.expires then
        T.refresh(http, creds)
    end
    local r = { n = 0 }
    local function pack(...) r = { n = select("#", ...), ... } end
    pack(pcall(fn))
    if r[1] then return unpack(r, 2, r.n) end
    if T.refresh and creds.refresh_token and C.err_code(r[2]) == 401 then
        T.refresh(http, creds)
        return fn()
    end
    error(r[2], 0)
end

-- Search queries: "id:123" looks a title up directly (like Mihon).
function C.id_query(query)
    local id = type(query) == "string" and query:match("^%s*id:%s*(%S+)%s*$")
    return id
end
function C.check_query(name, query)
    if type(query) ~= "string" or not query:find("%S") then C.fail(name, "enter a title to search") end
    return C.trim(query)
end

-- Search with simpler forms --------------------------------------------------
-- A tracker often knows a manga under another title than the source (only
-- the romaji one, no subtitle, no article), and finds nothing for the full
-- one. C.search_forms lists what to try, in order; C.search_any tries them.
C.MAX_SEARCH_FORMS = 8

local function squeeze(s) return (C.trim((s:gsub("%s+", " "))) or "") end
local function no_article(s) return (s:gsub("^[Tt]he%s+", ""):gsub("^[Aa]n?%s+", "")) end
-- The part before a subtitle: "Title: Subtitle", "Title - Subtitle", "Title (Other)".
local function main_part(s)
    local cut = #s + 1
    for _, pattern in ipairs({ "():%s", "()%s%-%s", "()%s–%s", "()%s—%s", "()%s%(", "()%s%[" }) do
        local at = s:match(pattern)
        if at and at < cut then cut = at end
    end
    return s:sub(1, cut - 1)
end
-- ASCII punctuation becomes spaces; letters of any script stay.
local function no_punctuation(s) return (s:gsub("['’]", ""):gsub("[%p]", " ")) end

--- The title a manga's address names: "/title/524v9-some-manga-name" gives
-- "some manga name". nil when the last part of the path is not a name.
function C.slug_title(url)
    if type(url) ~= "string" then return nil end
    local path = url:gsub("^%a[%w+.-]*://[^/]+", ""):gsub("[?#].*$", ""):gsub("/+$", "")
    local last = path:match("([^/]+)$")
    if not last then return nil end
    last = last:gsub("%.%a+$", "")
    local words = {}
    for word in last:gmatch("[^%-_%.%s]+") do
        -- Ids ("524v9", "12345", hex) are not part of the name.
        if word:match("^%a+$") and not (#word >= 8 and word:match("^%x+$")) then words[#words + 1] = word end
    end
    if #words < 2 then return nil end
    return table.concat(words, " ")
end

--- What to search for, in order: `query` as typed, then without a leading
-- article, without its subtitle, without punctuation, the other titles in
-- `others` (alternative titles, the title another tracker has), and last the
-- end of the title and its longest word. No doubles, at most
-- C.MAX_SEARCH_FORMS. "id:123" is looked up as it is.
function C.search_forms(query, others)
    local forms, seen = {}, {}
    local function add(form)
        if type(form) ~= "string" then return end
        form = squeeze(form)
        local key = form:lower()
        if #form < 2 or seen[key] or #forms >= C.MAX_SEARCH_FORMS then return end
        seen[key] = true
        forms[#forms + 1] = form
    end
    query = squeeze(type(query) == "string" and query or "")
    add(query)
    if query == "" or C.id_query(query) then return forms end
    local plain = no_article(query)
    add(plain)
    local main = main_part(plain)
    add(main)
    add(no_punctuation(main))
    add(no_punctuation(plain))
    for _, other in ipairs(type(others) == "table" and others or {}) do add(other) end
    -- Words of the title as written ("Senko-san" stays one word).
    local written = {}
    for word in main:gmatch("%S+") do written[#written + 1] = word end
    if #written > 2 then add(written[#written - 1] .. " " .. written[#written]) end
    if #written > 1 then
        local longest = ""
        for _, word in ipairs(written) do
            if #word >= #longest then longest = word end
        end
        if #longest >= 5 then add(longest) end
    end
    return forms
end

--- Runs search(form) for each form until one finds something. Returns its
-- results and the form; {} and nil when none did. An error on the first form
-- is raised, one on a later form ends the search.
function C.search_any(search, forms)
    for index, form in ipairs(forms) do
        local results
        if index == 1 then
            results = search(form)
        else
            local ok, value = pcall(search, form)
            if not ok then break end
            results = value
        end
        if type(results) == "table" and #results > 0 then return results, form end
    end
    return {}, nil
end

package.loaded[CACHE_KEY] = C
return C
