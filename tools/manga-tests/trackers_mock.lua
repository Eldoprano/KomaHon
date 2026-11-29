-- Shared helpers for tracker tests: a scripted fake of http.lua's
-- `http:request{...}` that enforces ok_codes like the real transport.
local json = require("dkjson")
local M = { count = 0 }

function M.check(condition, message)
    if not condition then
        -- Printed too: checks inside mocked requests are caught (and sanitised) by the tracker.
        io.stderr:write("FAIL: " .. message .. "\n")
        error("FAIL: " .. message, 2)
    end
    M.count = M.count + 1
end

function M.fails(fn, pattern, message)
    local ok, err = pcall(fn)
    M.check(not ok, message .. " (expected an error)")
    if pattern then
        M.check(tostring(err):find(pattern), message .. " (error was: " .. tostring(err) .. ")")
    end
    return tostring(err)
end

local function form_decode(s)
    local t = {}
    for k, v in s:gmatch("([^&=]+)=([^&]*)") do
        local function un(x) return (x:gsub("+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)) end
        t[un(k)] = un(v)
    end
    return t
end
M.form_decode = form_decode

-- Decoded request body: JSON table, form table, or nil.
function M.body(req)
    if not req.body then return nil end
    local ct = req.headers and req.headers["Content-Type"] or ""
    if ct:find("json") then return json.decode(req.body) end
    return form_decode(req.body)
end

-- script: list of steps { url = substring, method =, code =, body = table|string,
-- fail = error string, check = function(req, body) }
function M.http(script)
    local h = { calls = {}, script = script }
    function h:request(req)
        local n = #self.calls + 1
        self.calls[n] = req
        local step = self.script[n]
        if not step then io.stderr:write("Unexpected HTTP request #" .. n .. ": " .. tostring(req.url) .. "\n"); os.exit(1) end
        assert(step, "Unexpected HTTP request #" .. n .. ": " .. tostring(req.method) .. " " .. tostring(req.url))
        local function die(msg) io.stderr:write(msg .. "\n"); os.exit(1) end
        if step.url and not tostring(req.url):find(step.url, 1, true) then
            die("Request #" .. n .. " URL " .. tostring(req.url) .. " does not contain " .. step.url)
        end
        if step.method and req.method ~= step.method then
            die("Request #" .. n .. " method " .. tostring(req.method) .. " ~= " .. step.method)
        end
        if step.check then
            local ok, err = pcall(step.check, req, M.body(req))
            if not ok then io.stderr:write("Request #" .. n .. " check failed: " .. tostring(err) .. "\n"); os.exit(1) end
        end
        if step.fail then error(step.fail, 0) end
        local code = step.code or 200
        local body = step.body
        if type(body) == "table" then body = json.encode(body) end
        body = body or ""
        local accepted = false
        for _, c in ipairs(req.ok_codes or { 200 }) do if c == code then accepted = true end end
        if not accepted then
            error("HTTP " .. code .. " from " .. (tostring(req.url):match("^https?://([^/:?#]+)") or "?"), 0)
        end
        if req.full then return { body = body, code = code, headers = {} } end
        return body
    end
    function h:done()
        assert(#self.calls == #self.script, "Expected " .. #self.script .. " requests, got " .. #self.calls)
    end
    return h
end

-- Fixed clock: 2026-03-15 12:00 local time.
M.NOW = os.time({ year = 2026, month = 3, day = 15, hour = 12 })
M.TODAY = "2026-03-15"

function M.setup(repo)
    local plugin = repo .. "/plugins/mangalibrary.koplugin/"
    local C = dofile(plugin .. "trackers/common.lua")
    C.now = function() return M.NOW end
    C.random_source = function(n) return string.rep("\7", n) end
    M.C = C
    return plugin, C
end

function M.no_secret(s, secret, message)
    M.check(not tostring(s):find(secret, 1, true), message .. " (leaked secret)")
end

return M
