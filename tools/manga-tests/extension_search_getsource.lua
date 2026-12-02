-- Browse → Extensions: the search (top bar icon; by name, case-insensitive), Wi-Fi
-- asked for before installing, and "Get source" for a library manga whose
-- source is gone but whose extension the server lists (manga screen, Migrate,
-- Browse → Migrate). Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "ext-search-getsource")
local app, check, strings, tap = H.app, H.check, H.strings, H.tap
app.toast = function() end
local messages, confirms = {}, {}
app.message = function(_, text) messages[#messages + 1] = text end
app.confirm = function(_, text, ok, fn) confirms[#confirms + 1] = { text = text, ok = ok, fn = fn } end

app:setPref("browse_langs", { en = true })
app:setPref("show_nsfw", false)

local function ext(name, lang, extra)
    local e = { id = "suwayomi-ext:" .. name .. lang, name = name, lang = lang, version = "1.0", origin = "suwayomi",
        suwayomi = { pkgName = "pkg." .. name:lower() .. lang } }
    for k, v in pairs(extra or {}) do e[k] = v end
    return e
end
local EXTS = { ext("MangaDex", "en"), ext("MangaDex", "es"), ext("Comick", "en"), ext("Asura Scans", "en"),
    ext("Japanese Thing", "ja"), ext("Mangakakalot", "all"), ext("Reaper Scans", "en", { installed = true }) }
app.extensions.list = function() return EXTS end

-- ------------------------------------------------------------ search box
app:showTab("browse", { tab = 2 })
local b = app:top()
b:refresh()
local function has_icon(screen, name)
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and tostring(op.widget.file or ""):find("/" .. name .. ".svg", 1, true) then return op end
    end
end
check(not strings(b):find("Search extensions", 1, true), "no search row in the list")
local rows = b:extensionRows()
check(rows[1].icon ~= "search", "the list starts with the repos, not a search row")
local search_icon, refresh_icon = has_icon(b, "search"), has_icon(b, "refresh")
check(search_icon and refresh_icon and search_icon.y == refresh_icon.y and search_icon.x < refresh_icon.x,
    "search icon in the top bar, next to refresh")
check(strings(b):find("Comick", 1, true) and not strings(b):find("Japanese Thing", 1, true),
    "language filter applies without a search")

local inputs = {}
local real_input = app.input
app.input = function(_, title, value, cb) inputs[#inputs + 1] = { title = title, value = value, cb = cb } end
H.hitAt(b, search_icon.x + 4, search_icon.y + 4).tap()
check(#inputs == 1 and inputs[1].title == "Search extensions", "tapping the box asks for text (keyboard)")
inputs[1].cb("  MANGA ")
local seen = strings(b)
check(b.ext_query == "MANGA", "query trimmed")
check(seen:find("MangaDex", 1, true) and seen:find("Mangakakalot", 1, true), "matches by name, any case")
check(not seen:find("Comick", 1, true) and not seen:find("Asura", 1, true), "others are filtered out")
check(seen:find("3 extensions", 1, true), "match count shown: " .. seen)
inputs[1].cb("thing")
check(strings(b):find("Japanese Thing", 1, true), "a search also finds extensions outside the language filter")
inputs[1].cb("zzz")
check(strings(b):find("Nothing named", 1, true), "no match says so")
inputs[1].cb("reaper")
check(strings(b):find("Reaper Scans", 1, true), "installed extensions are found as well")
tap(b, "Clear")
check(b.ext_query == nil and strings(b):find("Comick", 1, true), "Clear leaves the search")
app.input = real_input

-- ------------------------------------------------------------ Wi-Fi first
local asked = {}
app.online = function(_, fn) asked[#asked + 1] = fn end
local installs = {}
app.extensions.install = function(_, row, cb) installs[#installs + 1] = row.name; cb() end
b:install(EXTS[3])
check(#asked == 1 and #installs == 0, "installing asks for Wi-Fi first")
asked[1]()
check(#installs == 1 and installs[1] == "Comick", "installs once connected")
app.extensions.uninstall = function(_, row, cb) installs[#installs + 1] = "un"; cb() end
b:uninstall(EXTS[3])
confirms[#confirms].fn()
check(#asked == 2 and #installs == 1, "uninstalling asks for Wi-Fi first")
asked[2]()
check(installs[2] == "un", "uninstalls once connected")
app.online = function(_, fn) return fn() end

-- ------------------------------------------------------------ Get source
-- A manga kept under a Mihon source this device lacks.
local MID = "2499283573021220255"
local function add(source, id, title, mihon)
    local entry = { source = source, favorite = true, manga = { id = id, title = title }, chapters = {},
        read = {}, fetched = {}, downloads = {}, categories = {}, mihon = mihon }
    app.library[source .. ":" .. id] = entry
    return entry
end
local lost = add("mihon:" .. MID, "/manga/one", "Lost Manga", { source_id = MID, source_name = "Asura Scans", lang = "en" })
local nameless = add("mihon:999", "/manga/two", "Nameless", { source_id = "999" })
app:save()

check(app:sourceGone(lost.source), "its source is gone")
local prov = app:sourceProvider(lost.source, lost)
check(prov and prov.name == "Asura Scans", "the server's extension list provides it")
check(app:sourceProvider(nameless.source, nameless) == nil, "unknown source name: no offer")
check(app.extensions:providerFor({ name = "MangaDex", lang = "en" }).lang == "en", "language decides between same names")
check(app.extensions:providerFor({ name = "MangaDex", lang = "es" }).lang == "es", "…the other way round too")
check(app.extensions:providerFor({ name = "Mangakakalot", lang = "en" }).lang == "all", "a multi-language extension fits")
check(app.extensions:providerFor({ name = "Reaper Scans", lang = "en" }) == nil, "an installed extension is not offered")
check(app.extensions:providerFor({ name = "Tachiyomi: Comick (en)", lang = "en" }).name == "Comick",
    "names compare without prefix and suffix")
check(app.extensions:providerFor({ name = "Nope", lang = "en" }) == nil, "no match: nothing")

-- Manga screen: the banner offers Get source; tapping installs and the manga works.
app.extensions.install = function(_, row, cb)
    installs[#installs + 1] = row.name
    row.installed = true
    -- The server now runs the source: the adapter shows up as suwayomi:<id>.
    app.sources["suwayomi:" .. MID] = { id = "suwayomi:" .. MID, name = "Asura Scans", lang = "en",
        chapters = function() return {} end }
    cb()
end
app:open("manga", { entry = lost, key = app:entryKey(lost) })
local m = app:top()
m:refresh()
local text = strings(m)
check(text:find("Install source", 1, true) and text:find("On the server: Asura Scans", 1, true), "banner offers Get source")
tap(m, "Install source")
check(installs[#installs] == "Asura Scans", "one tap installs the extension")
check(not app:sourceGone(lost.source) and app.sources[lost.source], "the manga's source works again")
check(app.sources[lost.source].alias_of == "suwayomi:" .. MID, "…as another name of the installed source")
check(app.settings:readSetting("source_aliases")[lost.source] == "suwayomi:" .. MID, "remembered")
app:pop()
for _, s in ipairs(app:sourceList()) do check(not s.alias_of, "an alias is not listed as a source") end
-- Restarting the app rebuilds the alias from the setting.
app.sources[lost.source] = nil
app:applyAliases()
check(app.sources[lost.source] ~= nil, "alias comes back at start")

-- Errors are shown.
local sad = add("mihon:" .. MID .. "1", "/manga/three", "Sad", { source_id = MID .. "1", source_name = "Comick", lang = "en" })
app.extensions.install = function(_, row, cb) cb("server said no") end
messages = {}
app:offerGetSource(sad, nil, nil)
check(messages[1] and messages[1]:find("server said no", 1, true), "install errors are shown")
check(app:sourceGone(sad.source), "still gone")

-- Installed but without this source id: Migrate instead.
app.extensions.install = function(_, row, cb) cb() end
messages = {}
local migrated
app:offerGetSource(sad, nil, function() migrated = true end)
check(migrated and messages[1]:find("Migrate", 1, true), "extension without that source: pick the manga again")

-- Migrate screen: the gone list has a Get source button where the server has it.
app:open("migrate", { gone = true })
local mg = app:top()
mg:refresh()
check(strings(mg):find("Install source", 1, true), "Migrate list: Get source for a source the server has")
local real_get = app.getSource
local calls = 0
app.getSource = function(_, id, entry, cb) calls = calls + 1; cb(nil, "migrate", prov) end
mg.search = function() end
tap(mg, "Install source")
check(calls == 1, "Get source in the Migrate list installs")
app.getSource = real_get
app:pop()

-- Browse → Migrate tab: the row has the button too.
app:showTab("browse", { tab = 3 })
local bm = app:top()
bm:refresh()
check(strings(bm):find("Install source", 1, true), "Browse Migrate tab: Get source")

-- Migrate targets are installed sources only (aliases are not targets).
for _, s in ipairs(app:sourceList()) do
    check(app.sources[s.id] == s and not s.alias_of, "target list: installed sources only")
end
print(string.format("extension_search_getsource: %d checks passed", H.count))
