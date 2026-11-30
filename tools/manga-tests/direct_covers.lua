-- Covers straight from the source's site with the server as fallback, and
-- the list of sites that refuse this reader, shared by cover and chapter
-- downloads and kept across chapters. No network.
local repo = assert(os.getenv("MANGA_REPO") or arg[1], "Set MANGA_REPO to the checkout path")
local P = repo .. "/plugins/mangalibrary.koplugin/"
-- The cover cache needs KOReader's UIManager, which needs a device (see grid.lua).
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-direct-covers-settings.lua")
G_defaults = require("luadefaults"):open()
G_reader_settings:saveSetting("sdl_window", { width = 600, height = 800 })
require("document/canvascontext"):init(require("device"))
local DirectHosts = dofile(P .. "directhosts.lua")
local Download = dofile(P .. "download.lua")
local Cache = dofile(P .. "covercache.lua")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local json = require("dkjson")
local lfs = require("libs/libkoreader-lfs")

local count = 0
local function check(value, message)
    if not value then error("FAIL: " .. message, 2) end
    count = count + 1
end
local function tmpdir()
    local dir = os.tmpname(); os.remove(dir); assert(lfs.mkdir(dir))
    return dir
end
local function hex(v) return (v:gsub("%x%x", function(b) return string.char(tonumber(b, 16)) end)) end
local PNG = hex("89504e470d0a1a0a0000000d4948445200000001000000010804000000b51c0c020000000b4944415478da6364f80f00010501012718e3660000000049454e44ae426082")
local function read(path)
    local f = io.open(path, "r")
    if not f then return "" end
    local s = f:read("*a"); f:close()
    return s
end

-- 1. The list of sites that refuse direct downloads.
do
    check(DirectHosts.site("https://i2.nhentai.example/galleries/1/2.jpg") == "nhentai.example"
        and DirectHosts.site("https://nhentai.example/x") == "nhentai.example", "image servers of one site count together")
    check(DirectHosts.site("https://cdn.manga.co.uk/x.jpg") == "manga.co.uk"
        and DirectHosts.site("https://203.0.113.9/x.jpg") == "203.0.113.9"
        and DirectHosts.site("ftp://x") == nil, "country-code names, addresses, other schemes")
    local dir = tmpdir()
    local file = dir .. "/hosts"
    local a = DirectHosts.new(file)
    check(not a:refuses("page", "https://i1.site.example/1.jpg"), "unknown site: try it")
    check(not a:failed("page", "https://i1.site.example/1.jpg") and not a:refuses("page", "https://i1.site.example/2.jpg"),
        "one failure is not enough")
    a:worked("page", "https://i2.site.example/2.jpg")
    check(not a:failed("page", "https://i1.site.example/3.jpg"), "a success in between starts the count again")
    check(a:failed("page", "https://i2.site.example/4.jpg") and a:refuses("page", "https://i3.site.example/5.jpg"),
        "two failures in a row: the site is left alone")
    check(not a:refuses("cover", "https://i1.site.example/c.jpg") and not a:refuses("page", "https://other.example/1.jpg"),
        "covers and other sites are judged on their own")
    -- Another process (a later chapter, the cover worker) sees it.
    local b = DirectHosts.new(file)
    check(b:refuses("page", "https://i9.site.example/1.jpg"), "remembered in the file for other downloads")
    b:failed("cover", "https://c.example/1.jpg"); b:failed("cover", "https://c.example/2.jpg")
    local saved = read(file)
    check(saved:find("page:site.example", 1, true) and saved:find("cover:c.example", 1, true), "both processes' sites are kept")
    -- Forgotten after a few hours.
    local f = assert(io.open(file, "w"))
    f:write(string.format("%d\tpage:site.example\n%d\tcover:c.example\n", os.time() - 5, os.time() + 600)); f:close()
    local c = DirectHosts.new(file)
    check(not c:refuses("page", "https://i1.site.example/1.jpg") and c:refuses("cover", "https://c.example/9.jpg"),
        "a site is tried again once its time is over")
    check(DirectHosts.FORGET_SECONDS >= 3600 and DirectHosts.FORGET_SECONDS <= 6 * 3600, "left alone for a few hours")
    local memory = DirectHosts.new()
    memory:failed("page", "https://m.example/1"); memory:failed("page", "https://m.example/2")
    check(memory:refuses("page", "https://m.example/3"), "without a file the list lives in memory")
    os.execute("rm -rf '" .. dir .. "'")
end

-- 2. Chapter downloads: a site that refused in one chapter is not tried in
--    the next, and a dead network is not held against the site.
do
    local dir = tmpdir()
    local function client(down)
        local http = { log = {} }
        function http:download(url, path)
            self.log[#self.log + 1] = url
            if down then error("HTTPS connection or timeout failed; check Wi-Fi", 0) end
            if url:find("blocked.example", 1, true) then error("HTTP 403 from blocked.example", 0) end
            local f = assert(io.open(path, "wb")); f:write(PNG); f:close()
        end
        return http
    end
    local function pages(n)
        local list = {}
        for i = 1, n do
            list[i] = { url = "https://komahon.example.org/api/v1/manga/1/chapter/1/page/" .. i,
                direct = { url = "https://i" .. i .. ".blocked.example/" .. i .. ".png", headers = {} } }
        end
        return list
    end
    local function run(http, chapter, n)
        return pcall(Download.run, http, "src", { id = "m", title = "M" }, { id = chapter, title = chapter }, pages(n), dir .. "/lib")
    end
    assert(lfs.mkdir(dir .. "/lib"))
    Download.direct_hosts = DirectHosts.new(dir .. "/hosts")
    -- Offline: every try fails, for the site and for the server.
    local offline = client(true)
    check(not run(offline, "c0", 2), "offline download fails")
    check(not Download.direct_hosts:refuses("page", "https://i1.blocked.example/1.png") and read(dir .. "/hosts") == "",
        "a dead network is not counted against the site")
    local first = client()
    check(run(first, "c1", 4), "chapter 1 saved through the server")
    check(#first.log == 6 and first.log[1]:find("blocked.example", 1, true) and first.log[3]:find("blocked.example", 1, true)
        and first.log[5]:find("komahon.example.org", 1, true), "two refused tries, then the server only")
    -- The next chapter runs in a new process: a new list object on the same file.
    Download.direct_hosts = DirectHosts.new(dir .. "/hosts")
    local second = client()
    check(run(second, "c2", 3), "chapter 2 saved")
    check(#second.log == 3 and not table.concat(second.log, " "):find("blocked.example", 1, true),
        "the next chapter goes straight to the server")
    Download.direct_hosts = nil
    local third = client()
    check(run(third, "c3", 3) and #third.log == 5, "without a shared list each chapter finds out for itself")
    os.execute("rm -rf '" .. dir .. "'")
end

-- 3. Asking the server where covers live.
do
    local dir = tmpdir()
    local function client(answer)
        local http = { calls = {} }
        function http:request(opts)
            self.calls[#self.calls + 1] = opts
            if type(answer) == "string" then error(answer, 0) end
            return answer
        end
        return http
    end
    local auth = { Authorization = "Basic eA==" }
    local covers = {
        { url = "https://komahon.example.org/api/v1/manga/7/thumbnail", headers = auth },
        { url = "https://komahon.example.org/jpeg/api/v1/manga/8/thumbnail", headers = auth },
        { url = "https://komahon.example.org/api/v1/manga/9/thumbnail", headers = auth },
        { url = "https://komahon.example.org/api/v1/manga/10/thumbnail", headers = auth },
        { url = "https://uploads.site.example/covers/a/b.jpg" },
        { url = nil },
    }
    local http = client({ code = 200, headers = {}, body = json.encode({ covers = {
        ["7"] = { url = "https://cdn.site.example/7.webp", referer = "https://site.example/" },
        ["8"] = { url = "https://cdn.site.example/8.jpg", referer = "" },
        ["9"] = { url = "http://cdn.site.example/9.jpg", referer = "https://site.example/" },
        ["77"] = { url = "https://cdn.site.example/77.jpg" },
    } }) })
    local got = Cache.directAddresses(http, covers, dir)
    check(#http.calls == 1 and http.calls[1].url == "https://komahon.example.org/komahon/v1/covers?ids=7,8,9,10",
        "one request for all covers of a server: " .. tostring(http.calls[1] and http.calls[1].url))
    check(http.calls[1].attempts == 1 and http.calls[1].timeout <= 15, "one quick request")
    local seven = got["https://komahon.example.org/api/v1/manga/7/thumbnail"]
    check(seven and seven.url == "https://cdn.site.example/7.webp" and seven.headers.Referer == "https://site.example/"
        and seven.headers.Authorization == nil, "the site's address with its Referer, without the server's login")
    local eight = got["https://komahon.example.org/jpeg/api/v1/manga/8/thumbnail"]
    check(eight and eight.url == "https://cdn.site.example/8.jpg" and eight.headers.Referer == nil, "covers behind the image converter too")
    local n = 0
    for _ in pairs(got) do n = n + 1 end
    check(n == 2, "plain-http, unknown and unasked addresses are left out")

    local plain = client({ code = 404, headers = {}, body = "Not found" })
    check(next(Cache.directAddresses(plain, covers, dir)) == nil, "a plain Suwayomi server: no addresses")
    Cache.directAddresses(plain, covers, dir)
    check(#plain.calls == 1, "and it is not asked again")
    local other = client({ code = 200, headers = {}, body = "{\"covers\":{}}" })
    Cache.directAddresses(other, { { url = "https://other.example.org/api/v1/manga/1/thumbnail" } }, dir)
    check(#other.calls == 1, "another server is asked on its own")
    local broken = client("HTTPS connection or timeout failed; check Wi-Fi")
    check(next(Cache.directAddresses(broken, { { url = "https://third.example.org/api/v1/manga/1/thumbnail" } }, dir)) == nil,
        "a failed request: covers come from the server as before")
    check(next(Cache.directAddresses({}, covers, dir)) == nil, "a client without requests: nothing asked")
    os.execute("rm -rf '" .. dir .. "'")
end

-- 4. The cover worker: site first, server as fallback, refusing sites left alone.
do
    local dir = tmpdir()
    local log = dir .. "-log"
    local function note(line)
        local f = assert(io.open(log, "a")); f:write(line, "\n"); f:close()
    end
    local cache = Cache.new(dir, function() end, function()
        local http = {}
        function http:request(opts)
            note("ask " .. opts.url)
            local ids, covers = opts.url:match("ids=(.*)$"), {}
            for id in ids:gmatch("%d+") do
                covers[id] = { url = (tonumber(id) < 20 and "https://cdn.good.example/" or "https://cdn.bad.example/") .. id .. ".png",
                    referer = "https://site.example/" }
            end
            return { code = 200, headers = {}, body = json.encode({ covers = covers }) }
        end
        function http:download(url, path, headers, _, _, opts)
            note(string.format("get %s referer=%s auth=%s attempts=%s", url, tostring(headers and headers.Referer),
                tostring(headers and headers.Authorization), tostring(opts and opts.attempts)))
            if url:find("bad.example", 1, true) then error("HTTP 403 from cdn.bad.example", 0) end
            local f = assert(io.open(path, "wb")); f:write(PNG); f:close()
        end
        return http
    end)
    cache.direct_hosts = DirectHosts.new(dir .. "-hosts")
    cache.busy = function() return true end -- one worker child: the log keeps its order
    local function item(id)
        return { cover_url = "https://komahon.example.org/api/v1/manga/" .. id .. "/thumbnail",
            cover_headers = { Authorization = "Basic eA==" } }
    end
    local function fetch(items)
        os.remove(log)
        assert(cache:start(items))
        local deadline = os.time() + 10
        while cache.worker and os.time() <= deadline do
            ffiutil.usleep(100000)
            if cache.worker then UIManager:unschedule(cache.worker.poll); cache:_poll() end
        end
        check(cache.worker == nil, "cover worker finished")
        return read(log)
    end
    local good = { item(1), item(2) }
    local out = fetch(good)
    check(select(2, out:gsub("ask ", "")) == 1 and out:find("covers?ids=1,2", 1, true), "one question for the page of covers")
    check(out:find("get https://cdn.good.example/1.png referer=https://site.example/ auth=nil attempts=1", 1, true),
        "cover from the site: Referer, no server login, one try")
    check(not out:find("get https://komahon.example.org", 1, true), "the server is not asked for covers the site gave")
    check(good[1].cover_path and cache:realPath(good[1].cover_url) == good[1].cover_path and good[2].cover_path,
        "saved under the cover's own address")

    local bad = { item(21), item(22), item(23) }
    out = fetch(bad)
    check(out:find("get https://cdn.bad.example/21.png", 1, true)
        and out:find("get https://komahon.example.org/api/v1/manga/21/thumbnail referer=nil auth=Basic eA==", 1, true),
        "a refused cover comes from the server, with its login")
    check(out:find("cdn.bad.example/22.png", 1, true) and not out:find("cdn.bad.example/23.png", 1, true),
        "after two refusals the site is left alone")
    check(bad[1].cover_path and bad[2].cover_path and bad[3].cover_path, "all three covers arrived")
    check(read(dir .. "-hosts"):find("cover:bad.example", 1, true), "and remembered for later batches")
    out = fetch({ item(24) })
    check(not out:find("cdn.bad.example", 1, true) and out:find("get https://komahon.example.org/api/v1/manga/24/thumbnail", 1, true),
        "the next batch goes straight to the server")
    check(not Download.direct_hosts and not DirectHosts.new(dir .. "-hosts"):refuses("page", "https://cdn.bad.example/1.png"),
        "refused covers say nothing about pages")
    cache:stop()
    os.execute("rm -rf '" .. dir .. "' '" .. log .. "' '" .. dir .. "-hosts'")
end

print(string.format("PASS direct covers: %d checks", count))
