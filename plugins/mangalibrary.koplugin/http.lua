-- Bounded HTTPS transport. Certificate chain AND hostname are verified before
-- sending HTTP headers. No global TLS defaults are weakened and no secrets log.
local socket = require("socket")
local http = require("socket.http")
local ssl = require("ssl")
local urlutil = require("socket.url")
local ltn12 = require("ltn12")
local json = require("dkjson")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Client = {}
Client.__index = Client
Client.MAX_ATTEMPTS = 4

function Client.new(execute)
    return setmetatable({ execute = execute, next_request = {} }, Client)
end

local function matches(cert, host)
    if cert.checkhost then return cert:checkhost(host) end
    -- LuaSec 1.3.2 lacks checkhost. Accept DNS SANs only, with a wildcard
    -- matching exactly one label; never fall back to a certificate CN.
    local extensions = cert:extensions() or {}
    local san = extensions["2.5.29.17"] or {}
    host = host:lower()
    for _, name in ipairs(san.dNSName or {}) do
        name = name:lower()
        if not name:find("%z") then
            if name == host then return true end
            if name:sub(1, 2) == "*." then
                local suffix = name:sub(2)
                local prefix = host:sub(1, #host - #suffix)
                if #prefix > 0 and not prefix:find("%.")
                    and host:sub(-#suffix) == suffix then return true end
            end
        end
    end
    return false
end

local function connection(deadline)
    local proxy = { sock = assert(socket.tcp()) }
    local function timeout(self)
        local left = deadline - socket.gettime()
        if left <= 0 then return nil, "Request time limit reached" end
        return self.sock:settimeout(math.min(10, left))
    end
    function proxy:settimeout() return timeout(self) end
    function proxy:connect(host, port)
        local ok, err = timeout(self)
        if not ok then return nil, err end
        ok, err = self.sock:connect(host, port)
        if not ok then return nil, err end
        local wrapped, wraperr = ssl.wrap(self.sock, {
            mode = "client", protocol = "any", verify = "peer",
            cafile = HERE .. "cacert.pem", options = { "all", "no_sslv2", "no_sslv3" },
        })
        if not wrapped then return nil, wraperr end
        self.sock = wrapped
        self.sock:sni(host)
        ok, err = timeout(self)
        if not ok then return nil, err end
        ok, err = self.sock:dohandshake()
        if not ok then return nil, err end
        local cert = self.sock:getpeercertificate()
        if not cert or not matches(cert, host) then return nil, "TLS hostname mismatch" end
        return 1
    end
    function proxy:send(...)
        local ok, err = timeout(self)
        if not ok then return nil, err end
        return self.sock:send(...)
    end
    function proxy:receive(...)
        local ok, err = timeout(self)
        if not ok then return nil, err end
        return self.sock:receive(...)
    end
    function proxy:close() return self.sock:close() end
    function proxy:getfd() return self.sock:getfd() end
    function proxy:dirty() return self.sock:dirty() end
    return proxy
end

local function request(url, headers, body, path, max_bytes, opts)
    opts = opts or {}
    -- LuaSocket replaces our TLS constructor when a global proxy is active.
    -- Refuse that route rather than silently bypass our hostname verification.
    assert(not http.PROXY, "Manga Library requires a direct connection; disable KOReader's HTTP proxy")
    assert(not url:find("[%z\r\n]"), "Invalid URL")
    local initial = assert(urlutil.parse(url), "Invalid URL")
    -- Plain HTTP is only for servers the user configured (e.g. a LAN Suwayomi).
    assert((initial.scheme == "https" or (opts.allow_http and initial.scheme == "http"))
        and initial.host and not initial.user,
        "Manga Library requires HTTPS URLs without embedded credentials")
    local deadline = socket.gettime() + (tonumber(opts.timeout) or 60)
    for _ = 1, 5 do
        local parsed = assert(urlutil.parse(url))
        assert((parsed.scheme == "https" or (opts.allow_http and parsed.scheme == "http"))
            and parsed.host and not parsed.user
            and not url:find("[%z\r\n]"), "Unsafe redirect")
        local same_origin = parsed.host:lower() == initial.host:lower()
            and parsed.scheme == initial.scheme
            and tostring(parsed.port or 443) == tostring(initial.port or 443)
        local method = opts.method or (body and "POST" or "GET")
        local h = { ["User-Agent"] = opts.user_agent or "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36 KOReader-MangaLibrary/0.2", ["Accept-Encoding"] = "identity" }
        for k, v in pairs(headers or {}) do
            assert(type(k) == "string" and k:match("^[%w!#$%%&'*+.^_`|~-]+$")
                and not tostring(v):find("[%z\r\n]"), "Invalid HTTP header")
            local name = k:lower()
            local credential = name == "authorization" or name == "cookie" or name == "proxy-authorization"
            if not credential or same_origin then h[k] = v end
        end
        if body then h["Content-Length"] = tostring(#body) end
        local chunks, size = {}, 0
        local file = path and assert(io.open(path, "wb"))
        local sink_issue
        local function sink(chunk, err)
            if err then return nil, err end
            if chunk then
                size = size + #chunk
                if size > max_bytes then
                    sink_issue = "Response exceeds size limit"
                    return nil, sink_issue
                end
                if socket.gettime() > deadline then
                    sink_issue = "Request time limit reached"
                    return nil, sink_issue
                end
                if file then
                    local ok, writeerr = file:write(chunk)
                    if not ok then
                        sink_issue = "Storage write failed"
                        return nil, writeerr
                    end
                else chunks[#chunks + 1] = chunk end
            end
            return 1
        end
        local conn
        local result = { pcall(http.request, {
            url = url, method = method, headers = h,
            source = body and ltn12.source.string(body), sink = sink, redirect = false,
            create = parsed.scheme == "https" and function() conn = connection(deadline); return conn end or nil,
        }) }
        if conn then pcall(conn.close, conn) end
        local closed = not file or file:close()
        local ok, code, response_headers = result[2], result[3], result[4] or {}
        if not result[1] or not ok or not closed then
            if path then os.remove(path) end
            if not closed or sink_issue == "Storage write failed" then
                error("Storage write failed; check available space and SD card", 0)
            end
            if sink_issue == "Response exceeds size limit" then
                error("Response exceeds size limit", 0)
            end
            local detail = tostring(result[1] and result[3] or result[2] or ""):lower()
            if detail:find("certificate", 1, true) or detail:find("hostname mismatch", 1, true)
                or detail:find("unknown ca", 1, true) then
                error("TLS certificate validation failed; check the Kobo date and Wi-Fi", 0)
            end
            error("HTTPS connection or timeout failed; check Wi-Fi", 0)
        end
        if code == 301 or code == 302 or code == 303 or code == 307 or code == 308 then
            assert(not body, "Redirect refused for authenticated POST")
            assert(response_headers.location, "Redirect without destination")
            url = urlutil.absolute(url, response_headers.location)
        else
            local accepted = tonumber(code) == 200
            if opts.ok_codes then
                accepted = false
                for _, c in ipairs(opts.ok_codes) do if c == tonumber(code) then accepted = true end end
            end
            if not accepted then
                if path then os.remove(path) end
                error("HTTP " .. tostring(code) .. " from " .. parsed.host ..
                    (code == 403 and "; source may require browser verification" or ""), 0)
            end
            local length = tonumber(response_headers["content-length"])
            if length and length ~= size then
                if path then os.remove(path) end
                error("Incomplete HTTP response", 0)
            end
            if opts.full then return table.concat(chunks), tonumber(code), response_headers end
            return path and (response_headers["content-type"] or "") or table.concat(chunks)
        end
    end
    error("Too many HTTPS redirects")
end

local function retryable(err)
    if type(err) ~= "string" then return false end
    if err:find("HTTPS connection or timeout failed", 1, true)
        or err:find("Incomplete HTTP response", 1, true) then return true end
    local status = tonumber(err:match("^HTTP (%d%d%d) from "))
    return status == 408 or status == 429 or (status and status >= 500 and status <= 599) or false
end

function Client:_request(url, headers, body, path, max_bytes, on_retry, opts)
    local parsed = urlutil.parse(url)
    local host = parsed and parsed.host and parsed.host:lower()
    local wait_until
    if host == "weebcentral.com" then
        -- Preserve the upstream extension's one request per two seconds limit.
        -- Reserve in the parent; sleep in its cancellable child, never the UI.
        wait_until = math.max(socket.gettime(), self.next_request[host] or 0)
        self.next_request[host] = wait_until + 2
    end
    local fn = function()
        if wait_until then socket.sleep(math.max(0, wait_until - socket.gettime())) end
        -- A worker can spend a minute inside one request. Keep retries finite,
        -- in the worker rather than the UI, and remove every incomplete part.
        for attempt = 1, self.MAX_ATTEMPTS do
            local res = { pcall(request, url, headers, body, path, max_bytes, opts) }
            local ok, result = res[1], res[2]
            if ok then
                if opts and opts.full then return { body = res[2], code = res[3], headers = res[4] } end
                return result
            end
            if path then os.remove(path) end
            if body or attempt == self.MAX_ATTEMPTS or not retryable(result) then
                error(tostring(result) .. (attempt > 1 and
                    string.format(" after %d attempts", attempt) or ""), 0)
            end
            local delay = math.min(2 ^ attempt, 8)
            if on_retry then on_retry(attempt + 1, self.MAX_ATTEMPTS, delay, result) end
            io.stdout:write(string.format("[mangalibrary HTTP] retry %d/%d in %ds: %s\n",
                attempt + 1, self.MAX_ATTEMPTS, delay, tostring(result)))
            io.stdout:flush()
            socket.sleep(delay)
        end
    end
    if self.execute then return self.execute(fn) end
    return fn()
end
function Client:get(url, headers) return self:_request(url, headers, nil, nil, 8 * 1024 * 1024) end
local function decode(body)
    local value, _, err = json.decode(body)
    assert(not err and type(value) == "table", "Invalid JSON response")
    return value
end
function Client:json(url) return decode(self:get(url)) end
function Client:post_json(url, body, headers)
    return decode(self:_request(url, headers, json.encode(body), nil, 4 * 1024 * 1024))
end
function Client:download(url, path, headers, max_bytes, on_retry, opts)
    return self:_request(url, headers, nil, path, max_bytes or 32 * 1024 * 1024, on_retry, opts)
end
-- Generic request. opts: method, headers, body, max_bytes, allow_http,
-- ok_codes, full (return {body, code, headers}). Used by Suwayomi, sync and
-- trackers. Returns body string (or table when opts.full).
function Client:request(opts)
    return self:_request(opts.url, opts.headers, opts.body, opts.path,
        opts.max_bytes or 16 * 1024 * 1024, nil, opts)
end
local function form_encode(fields)
    local parts = {}
    for k, v in pairs(fields) do
        parts[#parts + 1] = urlutil.escape(tostring(k)) .. "=" .. urlutil.escape(tostring(v))
    end
    table.sort(parts)
    return table.concat(parts, "&")
end
Client.form_encode = form_encode
function Client:post_form(url, fields, headers, opts)
    local h = { ["Content-Type"] = "application/x-www-form-urlencoded" }
    for k, v in pairs(headers or {}) do h[k] = v end
    opts = opts or {}
    opts.url, opts.headers, opts.body, opts.method = url, h, form_encode(fields), "POST"
    return self:request(opts)
end
-- JSON with explicit options (e.g. allow_http for a LAN server, auth headers).
function Client:json_opts(url, headers, opts)
    opts = opts or {}
    opts.url, opts.headers = url, headers
    return decode(self:request(opts))
end
Client.decode_json = decode
Client.matches = matches -- deterministic certificate-name tests
return Client
