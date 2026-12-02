-- Library duplicates, new-chapter auto download, the download list, parallel
-- downloads, the Kobo download folder, incognito mode, source names and
-- "Install all". Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "feedback-fixes")
local app, check = H.app, H.check
app.message = function() end
app.toast = function() end
local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
local Queue = dofile(root .. "/plugins/mangalibrary.koplugin/queue.lua")
local App = getmetatable(app).__index

local function chapters(prefix, n)
    local list = {}
    for i = n or 5, 1, -1 do list[#list + 1] = { id = prefix .. i, number = i, title = "Chapter " .. i } end
    return list
end
local function add(source, id, title, read, extra)
    local entry = { source = source, favorite = true, manga = { id = id, title = title }, chapters = chapters(id .. "/c"),
        read = {}, fetched = {}, downloads = {}, categories = {} }
    for _, n in ipairs(read) do entry.read[id .. "/c" .. n] = true end
    for k, v in pairs(extra or {}) do entry[k] = v end
    app.library[source .. ":" .. id] = entry
    return entry
end

-- Duplicates ---------------------------------------------------------------------
Fake.install(app, "suwayomi:111")
app:loadSources()
local keep = add("suwayomi:111", "/manga/alien-nine", "Alien Nine", { 1 })
local twin = add("mihon:111", "x", "Alien Nine", { 1, 2, 3 },
    { mihon = { source_id = 111, url = "/manga/alien-nine" } })
twin.downloads["x/c2"] = { path = "/tmp/none.cbz", number = 2 }
local solo = add("suwayomi:111", "/manga/solo", "Only Once Here", { 1 })
check(app:mihonKey(keep) == app:mihonKey(twin), "same Mihon source and url")
check(app:mergeDuplicates() == 1, "one copy merged")
check(keep.favorite and not twin.favorite and solo.favorite, "the working copy stays, the other leaves the library")
check(keep.read["/manga/alien-nine/c3"] and keep.read["/manga/alien-nine/c2"], "read progress carried over")
check(keep.downloads["/manga/alien-nine/c2"], "download record carried over")
check(app:mergeDuplicates() == 0, "nothing left to merge")
-- Same title, one working source and one removed source.
local a = add("suwayomi:111", "/manga/hajirao", "Hajirao Kimi ga Mitainda", { 1 })
local b = add("mangakakalot", "hajirao", "Hajirao Kimi ga Mitainda", { 1, 2 })
check(app:mergeDuplicates() == 1 and a.favorite and not b.favorite and a.read["/manga/hajirao/c2"],
    "same title on a removed source merged into the working copy")

-- Automatic download of new chapters ----------------------------------------------
local fin = { chapters = chapters("c", 4), read = { c1 = true, c2 = true, c3 = true, c4 = true }, downloads = {} }
local fresh = { { id = "c1", number = 1 } }
check(#App.newToDownload(fin, fresh) == 0, "a finished manga does not get chapter 1 again")
local mid = { chapters = chapters("c", 4), read = { c1 = true, c2 = true }, downloads = {} }
local list = App.newToDownload(mid, { { id = "c4", number = 4 }, { id = "c3", number = 3 }, { id = "c0", number = 0 } })
check(#list == 2 and list[1].id == "c3" and list[2].id == "c4", "unread chapters after the last read, oldest first")

-- The download list ------------------------------------------------------------------
local q = app.queue
q.items = {
    { id = "1", status = "done", temporary = true, manga = { id = "m", title = "M" }, chapter = { id = "t", title = "Online one" },
      source_id = "s", message = "Read online; removed after a day", ended = os.time() },
    { id = "2", status = "done", manga = { id = "m", title = "M" }, chapter = { id = "k", title = "Kept one" },
      source_id = "s", ended = os.time() },
    { id = "3", status = "done", manga = { id = "m", title = "M" }, chapter = { id = "o", title = "Old one" },
      source_id = "s", ended = os.time() - 2 * 86400 },
    { id = "4", status = "cancelled", manga = { id = "m", title = "M" }, chapter = { id = "x", title = "Old cancelled" },
      source_id = "s", ended = os.time() - 2 * 86400 },
    { id = "5", status = "failed", manga = { id = "m", title = "M" }, chapter = { id = "f", title = "Failed one" },
      source_id = "s", ended = os.time() - 2 * 86400, error = "boom" },
}
app:open("downloads")
local text = H.strings(app:top())
check(not text:find("Online one", 1, true), "read-online chapters are not listed")
check(text:find("Kept one", 1, true), "downloads are listed")
check(not text:find("Old one", 1, true) and not text:find("Old cancelled", 1, true), "finished rows older than a day are gone")
check(text:find("Failed one", 1, true), "failed rows stay for a retry")
app:pop()
check(app:queueLeft() == 0, "temporary rows do not count")

-- Parallel downloads -----------------------------------------------------------------
local pref = 1
q.parallel = function() return pref end
check(q:parallelLimit() == 1, "one at a time by default")
pref = 3; check(q:parallelLimit() == 3, "three")
pref = 9; check(q:parallelLimit() == Queue.MAX_PARALLEL, "at most MAX_PARALLEL")
check(app:pref("parallel_downloads") == 1, "default 1")

-- Kobo folder ---------------------------------------------------------------------------
check(App.koboFolder("/mnt/onboard/Manga", false) == "/mnt/onboard/.Manga", "hidden by default")
check(App.koboFolder("/mnt/onboard/.Manga", true) == "/mnt/onboard/Manga", "shown on request")
check(App.koboFolder("/mnt/sd/Manga", false) == "/mnt/sd/.Manga", "SD card too")
check(App.koboFolder("/mnt/onboard/Books/Manga", false) == "/mnt/onboard/Books/Manga", "other folders stay")
check(App.otherKoboPath("/mnt/onboard/Manga/a/b.cbz") == "/mnt/onboard/.Manga/a/b.cbz", "the other spelling")
check(App.otherKoboPath("/mnt/onboard/.Manga/a/b.cbz") == "/mnt/onboard/Manga/a/b.cbz", "and back")
check(App.otherKoboPath("/tmp/x.cbz") == nil, "not a Kobo path")
check(app:pref("show_in_kobo_library") == false, "hidden by default")
-- Stored paths are corrected when the file is under the other name.
local lfs = require("libs/libkoreader-lfs")
local real = H.tmp .. "/found.cbz"
local f = io.open(real, "wb"); f:write("x"); f:close()
local original = App.otherKoboPath
App.otherKoboPath = function(p) if p == "/mnt/onboard/Manga/found.cbz" then return real end return original(p) end
local moved = add("suwayomi:111", "kept", "Kept Path", {})
moved.downloads["kept/c1"] = { path = "/mnt/onboard/Manga/found.cbz" }
check(app:isDownloaded(moved, "kept/c1") and moved.downloads["kept/c1"].path == real, "a path under the other folder name resolves")
App.otherKoboPath = original

-- Incognito mode -----------------------------------------------------------------------
local Sleep = dofile(root .. "/plugins/mangalibrary.koplugin/sleepscreen.lua")
app:setPref("incognito", true)
local sleep_mode = Sleep.mode(app)
app:showTab("library")
sleep_mode = Sleep.mode(app)
check(sleep_mode == "logo", "incognito: the sleep screen shows the logo, got " .. tostring(sleep_mode))
app:setPref("sleep_screen", "page_always")
check(Sleep.mode(app) == "logo", "incognito: even 'always the current page' shows the logo")
local function has_incognito_icon()
    for _, op in ipairs(app:top().ops) do
        if op.kind == "widget" and op.widget.file and op.widget.file:find("incognito.svg", 1, true) then return true end
    end
    return false
end
app:showTab("library")
check(has_incognito_icon(), "incognito: the top bar shows its icon")
app:setPref("incognito", false)
app:showTab("library")
check(not has_incognito_icon(), "incognito off: no icon")
app:setPref("incognito", true)
app:setPref("incognito", false)
app:setPref("sleep_screen", "page")
check(Sleep.mode(app) == "logo", "page mode on a list screen is the logo anyway")
local Browse = dofile(root .. "/plugins/mangalibrary.koplugin/ui/browse.lua")
local asked
app.input = function(_, _, value, cb) asked = value; cb("secret words") end
app:setPref("incognito", true)
app.settings:delSetting("last_global_query")
local screen = { app = app }
Browse.globalSearch(screen)
check(app.settings:readSetting("last_global_query") == nil, "incognito: the search term is not stored")
app:pop()
app:setPref("incognito", false)
Browse.globalSearch(screen)
app:pop()
check(app.settings:readSetting("last_global_query") == "secret words", "normal mode remembers the last search")
check(app:pref("incognito") == false, "incognito is a stored setting")
app:setPref("incognito", true)
app:saveSettings()
check(app.prefs.incognito == true, "incognito stays on until it is turned off")
app:setPref("incognito", false)

-- Source names --------------------------------------------------------------------------
check(app:sourceName("suwayomi:7537715367149829912", true) == "Source 9912", "short number when nothing knows the name")
app.settings:saveSetting("source_names", { ["suwayomi:7537715367149829912"] = "Known Name" })
check(app:sourceName("suwayomi:7537715367149829912", true) == "Known Name", "a remembered name")
app.extensions.nameForId = function(_, id) if id == "4242" then return { name = "From List", lang = "en" } end end
add("suwayomi:4242", "m", "Some Manga", {})
app:rememberSourceNames()
check(app.settings:readSetting("source_names")["suwayomi:4242"] == "From List", "names from the extension list are remembered")

-- Install all ---------------------------------------------------------------------------
local rows = {
    { id = "e1", name = "Ext One" }, { id = "e2", name = "Ext Two" },
}
app.extensions.hasFullList = function() return true end
app.sourceFix = function(_, id)
    if id == "suwayomi:4242" then return { kind = "install", ext = rows[1], info = {} } end
    if id == "suwayomi:777" then return { kind = "install", ext = rows[2], info = {} } end
end
add("suwayomi:777", "m", "Another", {})
local missing = app:missingExtensions()
check(#missing == 2 and missing[1].name == "Ext One", "two extensions missing: " .. #missing)
local installed_names, steps = {}, {}
app.extensions.install = function(_, row, cb) installed_names[#installed_names + 1] = row.name; cb(nil) end
local done_err, done_n
app:installMissingSources(function(i, total, name) steps[#steps + 1] = i .. "/" .. total .. " " .. name end,
    function(err, n, failed) done_err, done_n = err, n end)
check(done_err == nil and done_n == 2 and #installed_names == 2, "both installed")
check(steps[1] == "1/2 Ext One" and steps[2] == "2/2 Ext Two", "progress reported")

print("feedback_fixes: " .. H.count .. " checks passed")
