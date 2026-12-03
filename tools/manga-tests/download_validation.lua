-- Run from the repository root with LuaJIT and LuaFileSystem available.
local repo = os.getenv("MANGA_REPO") or "."
local Download = dofile(repo .. "/plugins/mangalibrary.koplugin/download.lua")
local Zip = dofile(repo .. "/plugins/mangalibrary.koplugin/zip.lua")
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end
local root = os.tmpname()
os.remove(root)
assert(lfs.mkdir(root))
local count, archives = 0, {}
local function check(value, message)
    assert(value, message)
    count = count + 1
end
local function hex(value)
    return (value:gsub("%x%x", function(byte) return string.char(tonumber(byte, 16)) end))
end
local png = hex("89504e470d0a1a0a0000000d4948445200000001000000010804000000b51c0c020000000b4944415478da6364f80f00010501012718e3660000000049454e44ae426082")
local http = { calls = 0, payload = png }
function http:download(url, path, headers, max_bytes, on_retry)
    self.calls = self.calls + 1
    assert(headers.Referer == "https://example.test/")
    assert(max_bytes == Download.MAX_PAGE_BYTES)
    if self.retry_once then
        self.retry_once = false
        on_retry(2, 4, 2, "HTTPS connection or timeout failed; check Wi-Fi")
    end
    local f = assert(io.open(path, "wb"))
    assert(f:write(self.payload))
    assert(f:close())
    return "image/png"
end
local manga = { id = "../../series", title = "../Unsafe/name" }
local chapter = { id = "../chapter", title = "../Chapter 1" }
local pages = {
    { url = "https://example.test/1.png", headers = { Referer = "https://example.test/" } },
    { url = "https://example.test/2.png", headers = { Referer = "https://example.test/" } },
}
local function run(id, callback)
    local result = Download.run(http, "source", manga, {id = id or chapter.id, title = chapter.title}, pages, root, callback)
    archives[#archives + 1] = result
    return result
end
local function files(path, pattern, found)
    found = found or {}
    for name in lfs.dir(path) do
        if name ~= "." and name ~= ".." then
            local full = path .. "/" .. name
            if lfs.attributes(full, "mode") == "directory" then
                files(full, pattern, found)
            elseif name:match(pattern) then found[#found + 1] = full end
        end
    end
    return found
end
check(Zip.crc32("123456789") == 0xcbf43926, "Standard CRC32 vector")
local ok, err = pcall(run, nil, function(done) return done < 1 end)
check(not ok and err:find("cancelled"), "Cancellation is explicit")
check(http.calls == 1 and #files(root, "%.ok$") == 1, "Cancellation checkpoints completed page")
http.retry_once = true
local messages = {}
local final = run(nil, function(_, _, message) messages[#messages + 1] = message end)
check(http.calls == 2, "Resume reuses verified page")
check(table.concat(messages, "\n"):find("Page 2: retry 2/4 in 2s", 1, true),
    "Page retry and wait are visible in queue progress")
check(final:sub(1, #root + 1) == root .. "/" and not final:find("/%.%./"), "Safe output path")
check(#files(root, "%.ok$") == 0 and #files(root, "%.part$") == 0, "Success cleans checkpoints and temporary files")

ok = pcall(run, "corrupt", function(done) return done < 1 end)
check(not ok, "Second cancellation")
local saved = files(root, "^0001$")[1]
local f = assert(io.open(saved, "r+b"))
f:seek("set", 24)
f:write("X")
f:close()
local before = http.calls
run("corrupt")
check(http.calls == before + 2, "Corrupt checkpoint page is downloaded again")

before = http.calls
ok, err = pcall(run, "zipcancel", function(_, _, message) return message ~= "Creating CBZ" end)
check(not ok and err:find("cancelled"), "Packaging cancellation")
check(#files(root, "%.part$") == 0 and #files(root, "%.ok$") == 2, "Packaging cancellation retains only reusable pages")
run("zipcancel")
check(http.calls == before + 2, "Packaging resume uses existing pages")

-- A source whose image addresses change with every request (MangaDex)
-- names its pages with `key`: a resume keeps the pages it already has.
do
    local function keyed(host)
        return {
            { url = "https://" .. host .. ".example.test/tok/data/h/1.png", key = "data/h/1.png", headers = { Referer = "https://example.test/" } },
            { url = "https://" .. host .. ".example.test/tok/data/h/2.png", key = "data/h/2.png", headers = { Referer = "https://example.test/" } },
        }
    end
    local shared = pages
    pages = keyed("node-a")
    before = http.calls
    ok = pcall(run, "keyed", function(done) return done < 1 end)
    check(not ok and http.calls == before + 1, "(first page fetched, then stopped)")
    pages = keyed("node-b")
    run("keyed")
    check(http.calls == before + 2, "a new image server does not download a finished page again")
    -- Without a key the address is the identity, as before.
    pages = { { url = "https://node-a.example.test/x/1.png", headers = { Referer = "https://example.test/" } },
        { url = "https://node-a.example.test/x/2.png", headers = { Referer = "https://example.test/" } } }
    before = http.calls
    ok = pcall(run, "unkeyed", function(done) return done < 1 end)
    pages[1].url, pages[2].url = "https://node-b.example.test/x/1.png", "https://node-b.example.test/x/2.png"
    run("unkeyed")
    check(http.calls == before + 3, "without a key a changed address is a different page")
    -- A different file under the same position is fetched again.
    pages = keyed("node-a")
    before = http.calls
    ok = pcall(run, "rekeyed", function(done) return done < 1 end)
    pages = keyed("node-a"); pages[1].key = "data/other/1.png"
    run("rekeyed")
    check(http.calls == before + 3, "a page whose key changed is downloaded again")
    pages = shared
end

for i, bad in ipairs({"<!doctype html>blocked", png:sub(1, -3), "\000\000\000\024ftypavifxxxxxxxxxxxxxxxx"}) do
    http.payload = bad
    ok, err = pcall(run, "bad" .. i)
    check(not ok and err:find("unsupported image"), "Reject HTML, truncated PNG and AVIF")
end
http.payload = png
local limit = Download.MAX_CHAPTER_BYTES
Download.MAX_CHAPTER_BYTES = #png
ok, err = pcall(run, "budget")
Download.MAX_CHAPTER_BYTES = limit
check(not ok and err:find("512 MiB"), "Chapter byte limit enforced")
local page_limit = Download.MAX_PAGE_BYTES
Download.MAX_PAGE_BYTES = #png - 1
ok, err = pcall(run, "pagebudget")
Download.MAX_PAGE_BYTES = page_limit
check(not ok and err:find("32 MiB"), "Page byte limit enforced")
local time_limit = Download.MAX_SECONDS
Download.MAX_SECONDS = 0
before = http.calls
ok, err = pcall(run, "deadline")
Download.MAX_SECONDS = time_limit
check(not ok and err:find("30%-minute") and before == http.calls, "Time tripwire prevents new work")
local many = {}
for i = 1, 1001 do many[i] = pages[1] end
ok, err = pcall(Download.run, http, "source", manga, chapter, many, root)
check(not ok and err:find("1000%-page"), "Page count limit")
local one = run("same/title")
local two = run("same?title")
check(one ~= two, "Different chapter IDs do not collide after sanitisation")

-- Reading online can ask for a page further on: it comes next, then the
-- page after it, the one before it, the pages after, then the rest.
do
    local six = {}
    for n = 1, 6 do six[n] = { url = "https://example.test/w" .. n .. ".png", headers = { Referer = "https://example.test/" } } end
    local order = {}
    local jumper = { payload = png, calls = 0 }
    function jumper:download(url, path, headers, max_bytes, on_retry)
        order[#order + 1] = tonumber(url:match("w(%d+)%.png"))
        if #order == 1 then
            -- After page 1 the reader asks for page 4.
            local _, _, working = Download.paths(root, "source", manga, { id = "jump", title = "Jump" })
            local f = assert(io.open(working .. "/.want", "w")); f:write("4\n"); f:close()
        end
        return http.download(setmetatable({ calls = 0, payload = png }, { __index = http }), url, path, headers, max_bytes, on_retry)
    end
    local seen = {}
    local result = Download.run(jumper, "source", manga, { id = "jump", title = "Jump" }, six, root,
        function(done, total, message)
            if message == "Page saved" then seen[#seen + 1] = done end
        end)
    check(lfs.attributes(result, "mode") == "file", "jump-ahead chapter published")
    os.remove(result) -- not one of the two-page archives download_zip.py checks
    check(table.concat(order, ",") == "1,4,5,3,6,2", "wanted page, the next, the one before, then on, then the rest: " .. table.concat(order, ","))
    check(table.concat(seen, ",") == "1,2,3,4,5,6", "progress counts pages done: " .. table.concat(seen, ","))
    local _, _, working = Download.paths(root, "source", manga, { id = "jump", title = "Jump" })
    check(lfs.attributes(working, "mode") == nil, "working folder (with .want) removed after publishing")
end
local manifest = assert(io.open(root .. "/archives.txt", "w"))
for _, path in ipairs(archives) do manifest:write(path, "\n") end
manifest:close()
print("Download tests passed: " .. count .. " checks")
print("ZIP_MANIFEST=" .. root .. "/archives.txt")
