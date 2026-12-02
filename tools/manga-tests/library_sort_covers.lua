-- Wording of a missing source, the library's default sort (last read, most
-- recent first, also when picked in the sheet), and covers: images padded by
-- the site are accepted, failures are retried with a backoff and a few
-- attempts, and a manga with no cover address asks its source again.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "library-sort-covers")
local app, check, strings, tap = H.app, H.check, H.strings, H.tap
local Cache = dofile(app.HERE .. "covercache.lua")

-- ----------------------------------------------------------- default sort
check(app:pref("library_sort") == "last_read" and app:pref("library_sort_desc") == true,
    "new installs: last read, newest first")
local function entry(title, time)
    local e = { source = "fake", favorite = true, manga = { id = title, title = title }, chapters = {},
        read = {}, fetched = {}, downloads = {}, categories = {}, history = time and { chapter_id = "1", time = time } or nil }
    app.library["fake:" .. title] = e
    return e
end
entry("Alpha", 100); entry("Bravo", 300); entry("Charlie", 200); entry("Delta", nil)
app:showTab("library")
local lib = app:top()
local function order()
    lib.list_cache = nil
    local out = {}
    for _, e in ipairs(lib:_entries()) do out[#out + 1] = e.manga.title end
    return table.concat(out, ",")
end
check(order() == "Bravo,Charlie,Alpha,Delta", "last read: most recent first, never read last: " .. order())
-- Picking a sort in the sheet starts in its natural direction.
app:setPref("library_sort", "alpha"); app:setPref("library_sort_desc", false)
check(order() == "Alpha,Bravo,Charlie,Delta", "alphabetical runs upwards")
app:open("options", { kind = "library_display" })
local sheet = app:top()
sheet:refresh()
tap(sheet, "Alphabetically ↑")
local picker = app:top()
picker:refresh()
tap(picker, "Last read")
check(app:pref("library_sort") == "last_read" and app:pref("library_sort_desc") == true,
    "choosing Last read in the sheet: newest first")
check(order() == "Bravo,Charlie,Alpha,Delta", "...as shown")
tap(picker, "Alphabetically")
check(app:pref("library_sort_desc") == false, "choosing alphabetical: A to Z")
app:pop(); app:pop()

-- ----------------------------------------------------------- wording
check(app.GONE_TEXT == "Source not available" and app.MISSING_TEXT == "Source not installed", "texts")
local real = app.canInstallSource
app.canInstallSource = function() return true end
check(app:missingText("mihon:1") == "Source not installed", "installable: not installed")
app.canInstallSource = function() return false end
check(app:missingText("mihon:1") == "Source not available", "nothing to install: not available")
app.canInstallSource = real

-- ----------------------------------------------------------- image check
local function write(name, bytes)
    local path = H.tmp .. "/" .. name
    local f = assert(io.open(path, "wb")); f:write(bytes); f:close()
    return path
end
local jpg = "\255\216\255\224" .. string.rep("x", 40) .. "\255\217"
check(Cache.image_type(write("a.jpg", jpg)) == "jpg", "complete jpeg")
check(Cache.image_type(write("b.jpg", jpg .. string.rep("\0", 12))) == "jpg", "jpeg padded with zero bytes")
check(not pcall(Cache.image_type, write("c.jpg", jpg:sub(1, 30) .. string.rep("y", 30))), "cut jpeg is refused")
local png = "\137PNG\013\010\026\010" .. string.rep("z", 30) .. "\000\000\000\000IEND\174\066\096\130"
check(Cache.image_type(write("a.png", png .. "\n")) == "png", "png with a trailing byte")
local body = "WEBP" .. string.rep("w", 30)
local riff = "RIFF" .. string.char(#body % 256, math.floor(#body / 256), 0, 0) .. body
check(Cache.image_type(write("a.webp", riff .. "\0\0")) == "webp", "webp with padding")
check(not pcall(Cache.image_type, write("b.webp", riff:sub(1, 20))), "cut webp is refused")

-- ----------------------------------------------------------- failure backoff
local dir = H.tmp .. "/cc"
local cache = Cache.new(dir, function() end)
local url = "https://example.org/c.jpg"
check(not cache:_failed(url), "untried")
cache:_countFailure(url, os.time())
check(cache:_failed(url) and not cache:gaveUp(url), "failed once: waits")
cache:_saveLog()
local fresh = Cache.new(dir, function() end)
check(fresh:_failed(url), "remembered across restarts")
fresh:_log()[Cache.key(url)].t = os.time() - 7 * 3600
check(not fresh:_failed(url), "retried after the first wait")
for _ = 1, 3 do fresh:_countFailure(url, os.time() - 100 * 3600) end
check(fresh:gaveUp(url) and fresh:_failed(url), "given up after a few attempts")
fresh:forgive(url)
check(not fresh:_failed(url) and not fresh:gaveUp(url), "a new address starts over")

-- ----------------------------------------------------------- repair
local asked = {}
app.sources.fake = { id = "fake", name = "Fake", details = function(_, _, manga)
    asked[#asked + 1] = manga.title
    return { cover_url = "https://server/api/v1/manga/7/thumbnail", cover_headers = {} }
end }
app.isOnline = function() return true end
local started = {}
app.covers = Cache.new(H.tmp .. "/cc2", function() end)
app.covers.start = function(_, items) started[#started + 1] = items end
for _, e in pairs(app.library) do e.manga.cover_url = "https://cdn.example/" .. e.manga.title .. ".jpg" end
local bare = entry("Yuru Yuru", nil)
bare.manga.cover_url = nil
local gave = entry("Gave Up", nil)
gave.manga.cover_url = "https://old.example/x.jpg"
for _ = 1, 4 do app.covers:_countFailure(gave.manga.cover_url, os.time()) end
local fine = entry("Fine", nil)
fine.manga.cover_url = "https://fine.example/x.jpg"
app:missingCovers(30)
check(#asked == 2, "no address / given up: details asked once each, not for the others: " .. table.concat(asked, ","))
check(bare.manga.cover_url == "https://server/api/v1/manga/7/thumbnail", "a manga without an address gets the server's")
check(gave.manga.cover_url == "https://server/api/v1/manga/7/thumbnail", "...and one whose address was given up")
check(#started >= 2, "their covers are fetched at once")
asked = {}
app:missingCovers(30)
check(#asked == 0, "each manga once per start")
print(string.format("library_sort_covers: %d checks passed", H.count))
