-- Run with KOReader LuaJIT after require("setupkoenv"); pass repo root as arg[1].
local root = arg[1] or "."
local HTTP = dofile(root .. "/plugins/mangalibrary.koplugin/http.lua")
local transport = require("socket.http")
local count = 0
local function check(value, message)
    assert(value, message)
    count = count + 1
end
local function cert(names)
    return { extensions = function() return { ["2.5.29.17"] = { dNSName = names } } end }
end
for _, host in ipairs({ "example.org", "EXAMPLE.ORG" }) do
    check(HTTP.matches(cert({ "example.org" }), host), "Exact SAN matches")
end
check(HTTP.matches(cert({ "*.example.org" }), "cdn.example.org"), "One-label wildcard")
for _, host in ipairs({ "example.org", "a.b.example.org", "badexample.org", "example.org.evil.test" }) do
    check(not HTTP.matches(cert({ "*.example.org" }), host), "Wildcard does not overmatch")
end
check(not HTTP.matches(cert({ "example.org\0.evil.test" }), "example.org"), "NUL certificate rejected")
check(not HTTP.matches(cert({}), "example.org"), "No CN fallback")

local calls, replies
local function setup(items)
    calls, replies = {}, items
    transport.PROXY = nil
    transport.request = function(request)
        calls[#calls + 1] = request
        local reply = assert(replies[#calls], "Unexpected request")
        if reply.fail then return nil, reply.fail end
        local ok, err = request.sink(reply.body or "ok")
        if not ok then return nil, err end
        return 1, reply.code or 200, reply.headers or {}
    end
end
local client = HTTP.new()
setup({ { headers = { ["content-length"] = "2" } } })
check(client:get("https://example.org") == "ok", "GET response")
check(calls[1].redirect == false and calls[1].create, "Custom verified TLS transport and explicit redirects")
for _, address in ipairs({ "http://example.org", "https://u:p@example.org", "https://example.org/\r\nHeader: bad" }) do
    setup({})
    check(not pcall(client.get, client, address) and #calls == 0, "Unsafe URL rejected before connection")
end
for _, headers in ipairs({ { ["Bad\r\nHeader"] = "x" }, { Test = "x\r\ny" }, { Test = "x\0y" } }) do
    setup({})
    check(not pcall(client.get, client, "https://example.org", headers) and #calls == 0, "Header injection rejected")
end
for _, destination in ipairs({ "https://other.example/", "https://example.org:444/" }) do
    setup({ { code = 302, headers = { location = destination } }, {} })
    check(client:get("https://example.org", { Authorization = "secret", Cookie = "cookie", Referer = "public" }) == "ok", "Redirect followed")
    check(calls[2].headers.Authorization == nil and calls[2].headers.Cookie == nil, "Cross-origin credentials stripped")
end
setup({ { code = 302, headers = { location = "/next" } }, {} })
client:get("https://example.org", { Authorization = "secret" })
check(calls[2].headers.Authorization == "secret", "Same-origin credentials retained")
setup({ { code = 302, headers = { location = "http://example.org/" } } })
check(not pcall(client.get, client, "https://example.org") and #calls == 1, "HTTPS downgrade rejected")
setup({ { code = 307, headers = { location = "https://other.example" } } })
check(not pcall(client.post_json, client, "https://example.org", {}, { Authorization = "secret" }) and #calls == 1,
    "Authenticated POST never redirected")
setup({})
transport.PROXY = "http://proxy.example:8080"
check(not pcall(client.get, client, "https://example.org") and #calls == 0, "Global proxy cannot bypass TLS constructor")
local path = os.tmpname()
setup({ { body = "oversize" } })
check(not pcall(client.download, client, "https://example.org", path, nil, 2), "Download size bounded")
check(io.open(path, "rb") == nil, "Rejected download removed")
setup({ { code = 403 } })
local ok, err = pcall(client.get, client, "https://example.org")
check(not ok and err:find("403") and err:find("browser verification"), "Source blocking explained")
check(#calls == 1, "Browser verification is not retried")
setup({ { body = '{"value":true}' } })
check(client:json("https://example.org").value == true, "JSON decoded")
local socket = require("socket")
local real_time, real_sleep = socket.gettime, socket.sleep
local clock, delays = 100, {}
socket.gettime = function() return clock end
socket.sleep = function(seconds) delays[#delays + 1] = seconds; clock = clock + seconds end
setup({ { code = 503 }, { body = "ok" } })
check(client:get("https://example.org") == "ok" and #calls == 2,
    "Temporary server failure recovers within the same queued job")
check(delays[#delays] == 2, "First transient failure waits two seconds")
setup({ { fail = "timeout" }, { fail = "connection reset" }, { body = "ok" } })
check(client:get("https://example.org") == "ok" and #calls == 3,
    "Transient socket errors are retried")
check(delays[#delays - 1] == 2 and delays[#delays] == 4, "Retry backoff is bounded and increasing")
setup({ { code = 429 }, { body = "ok" } })
check(client:get("https://example.org") == "ok" and #calls == 2,
    "HTTP rate limit is retried")
setup({ { fail = "certificate verify failed" } })
ok, err = pcall(client.get, client, "https://example.org")
check(not ok and err:find("TLS certificate") and #calls == 1,
    "Certificate failures are hard errors")
setup({ { body = "ok", headers = { ["content-length"] = "3" } },
    { body = "good", headers = { ["content-length"] = "4" } } })
local retried = {}
check(client:download("https://example.org", path, nil, nil,
    function(attempt, maximum, delay, reason)
        retried[#retried + 1] = { attempt, maximum, delay, reason }
    end) ~= nil, "Truncated page is retried")
local file = assert(io.open(path, "rb"))
check(file:read("*a") == "good" and #calls == 2,
    "Incomplete attempt is removed before the valid page is saved")
file:close()
os.remove(path)
check(#retried == 1 and retried[1][1] == 2 and retried[1][2] == 4,
    "Retry callback reports progress")
setup({ { code = 502 }, { code = 502 }, { code = 502 }, { code = 502 } })
ok, err = pcall(client.get, client, "https://example.org")
check(not ok and #calls == 4 and err:find("after 4 attempts"),
    "Retries stop after four attempts")
setup({ { code = 503 } })
ok, err = pcall(client.post_json, client, "https://example.org", { value = true })
check(not ok and #calls == 1, "Authenticated mutations are not automatically repeated")
setup({ {}, {}, {} })
delays = {}
local scheduled_client = HTTP.new(function(fn) return fn() end)
scheduled_client:get("https://weebcentral.com/search/data")
scheduled_client:get("https://weebcentral.com/chapters/123")
scheduled_client:get("https://example.org")
check(#delays == 2 and delays[1] == 0 and delays[2] == 2, "WeebCentral rate limit, unrelated hosts unaffected")
socket.gettime, socket.sleep = real_time, real_sleep
print("HTTP tests passed: " .. count .. " checks (mocked requests, real URL parser and JSON library)")
