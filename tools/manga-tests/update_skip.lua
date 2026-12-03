-- Library update covers manga with Keep updated on, leaves out sources and
-- galleries (app.lua updateLibrary, updateSkipReason, skipsSourceInUpdates;
-- suwayomi.lua updateStrategy; ui/options.lua "Sources"; ui/browse.lua source
-- menu): manga their extension marks "fetch once" are skipped once they have
-- chapters, a source the reader leaves out is skipped whole, and the summary
-- says how many were skipped and why.
-- Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "update-skip")
local app, check = H.app, H.check
local UIManager = require("ui/uimanager")

-- The Suwayomi server tells which manga never get new chapters; servers
-- with an older schema are not asked.
do
    local Suwayomi = dofile(root .. "/plugins/mangalibrary.koplugin/suwayomi.lua")
    local c = Suwayomi.new({}, { url = "https://komahon.example.org" })
    local function details(strategy)
        return c:_details({ id = 7, title = "T", url = "/g/7", status = "COMPLETED", updateStrategy = strategy })
    end
    check(details("ONLY_FETCH_ONCE").update_strategy == "fetch_once", "ONLY_FETCH_ONCE is kept")
    check(details("ALWAYS_UPDATE").update_strategy == "always", "ALWAYS_UPDATE is kept")
    check(details(nil).update_strategy == nil, "no strategy from an older server")
    c._schema = { fetch_both = true }
    check(c:_detailFields():find("updateStrategy", 1, true), "the current schema is asked for updateStrategy")
    c._schema = { fetch_both = false, legacy_fetch = true }
    check(not c:_detailFields():find("updateStrategy", 1, true), "an older schema is not")
end

local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
Fake.install(app, "comics", "gallery", "mixed")
for k in pairs(app.library) do app.library[k] = nil end
local function fav(source, id, opts)
    opts = opts or {}
    local chapters = opts.chapters or { { id = id .. "-c1", number = 1 } }
    local e = { source = source, favorite = true, chapters = chapters, fetched = {}, read = {},
        manga = { id = id, title = id, status = opts.status or "ongoing", update_strategy = opts.strategy },
        mihon = opts.mihon, details_update = os.time(), keep_updated = opts.keep ~= false or nil }
    for _, c in ipairs(chapters) do e.fetched[c.id] = 0 end
    app.library[source .. ":" .. id] = e
    return e
end
fav("comics", "series-a"); fav("comics", "series-b", { strategy = "always" })
fav("gallery", "g1", { strategy = "fetch_once" }); fav("gallery", "g2", { strategy = "fetch_once" })
-- Restored from a Mihon backup: updateStrategy 1 is ONLY_FETCH_ONCE.
fav("gallery", "g3", { mihon = { update_strategy = 1 } })
-- Just added, its one chapter not fetched yet: fetched once.
fav("gallery", "g-new", { strategy = "fetch_once", chapters = {} })
fav("mixed", "m-series"); fav("mixed", "m-gallery", { strategy = "fetch_once" })
fav("gone", "old")

-- Runs an update with chapter lists counted per manga; returns the summary.
local function update()
    local real = { job = app.job, online = app.online, toast = app.toast, tick = UIManager.nextTick, notify = app.notifyTop }
    local fetched, said = {}, nil
    for _, id in ipairs({ "comics", "gallery", "mixed" }) do
        app.sources[id].chapters = function(_, _, manga)
            fetched[#fetched + 1] = manga.id
            return { { id = manga.id .. "-c1", number = 1 } }
        end
    end
    app.job = function(_, fn, on_done, on_error)
        local ok, result = pcall(fn, {})
        if ok then on_done(result) else on_error(tostring(result)) end
        return {}
    end
    app.online = function(_, fn) return fn() end
    app.notifyTop = function() end
    UIManager.nextTick = function(_, fn) return fn() end
    app.toast = function(_, text) said = text end
    app.update_job = nil
    app:updateLibrary()
    app.update_job = nil
    app.job, app.online, app.toast, UIManager.nextTick, app.notifyTop = real.job, real.online, real.toast, real.tick, real.notify
    table.sort(fetched)
    return table.concat(fetched, " "), said
end

local fetched, said = update()
check(fetched == "g-new m-series series-a series-b", "galleries with chapters are skipped: " .. fetched)
check(said and said:find("Skipped 5: 4 complete galleries, 1 source not available", 1, true),
    "the summary says what was skipped and why: " .. tostring(said))

-- Manga without Keep updated are not touched.
fav("comics", "series-off", { keep = false })
fetched = update()
check(not fetched:find("series-off", 1, true), "only manga kept updated are updated: " .. fetched)
check(app:keptUpdatedCount() == 9, "kept updated are counted")

-- The reader leaves a source out: none of its manga are updated.
app:setSkipSourceInUpdates("comics", true)
fetched, said = update()
check(fetched == "m-series", "a source left out is skipped whole: " .. fetched)
check(said:find("2 from sources left out", 1, true), "the summary names the left-out source: " .. said)
app:setSkipSourceInUpdates("comics", false)

-- With the other skip settings, every reason is counted.
app:setSkipSourceInUpdates("comics", false)
app.library["mixed:m-series"].manga.status = "completed"
app:setPref("update_only_ongoing", true)
fetched, said = update()
check(said:find("1 completed", 1, true) and said:find("5 complete galleries", 1, true),
    "completed series and galleries are counted: " .. said)
app:setPref("update_only_ongoing", false)
app.library["mixed:m-series"].manga.status = "ongoing"

-- Everything skipped: nothing to update, and why.
for _, id in ipairs({ "comics", "gallery", "mixed" }) do app:setSkipSourceInUpdates(id, true) end
fetched, said = update()
check(fetched == "" and said:find("Nothing to update", 1, true) and said:find("Skipped 9", 1, true),
    "nothing to update says why: " .. said)
app.settings:saveSetting("update_skip_sources", nil)
-- Nothing kept updated: say how to turn it on.
for _, e in pairs(app.library) do e.keep_updated = nil end
fetched, said = update()
check(fetched == "" and said:find("Keep updated", 1, true), "none kept updated says where to turn it on: " .. said)

-- The automatic check: once a day, on Wi-Fi, when the app opens.
for _, e in pairs(app.library) do if e.manga.id == "series-a" then e.keep_updated = true end end
local ran = 0
local real_update, real_online = app.updateLibrary, app.isOnline
app.updateLibrary = function() ran = ran + 1 end
app:setPref("last_library_update", 0)
app.isOnline = function() return false end
app:autoUpdateLibrary()
check(ran == 0, "no automatic update without Wi-Fi")
app.isOnline = function() return true end
app:autoUpdateLibrary()
check(ran == 1, "an automatic update when a day has passed")
app:setPref("last_library_update", os.time() - 3600)
app:autoUpdateLibrary()
check(ran == 1, "not twice in a day")
app:setPref("last_library_update", os.time() - 25 * 3600)
app:setPref("update_on_open", false)
app:autoUpdateLibrary()
check(ran == 1, "not when turned off")
app.updateLibrary, app.isOnline = real_update, real_online
app:setPref("update_on_open", true)

-- Keep updated on the manga page replaces the reading direction button.
app:showTab("library")
app:open("manga", { entry = app.library["comics:series-b"] })
local mp = app:top()
local text = H.strings(mp)
check(text:find("Keep updated", 1, true) and not text:find("Left to right", 1, true), "manga page offers Keep updated:\n" .. text)
H.tap(mp, "Keep updated")
check(app.library["comics:series-b"].keep_updated == true, "a tap turns it on")
check(H.strings(app:top()):find("Keeping updated", 1, true), "the button shows it is on")
app:setFavorite(app.library["comics:series-b"], false)
check(app.library["comics:series-b"].keep_updated == nil, "leaving the library clears it")
app:pop()

-- Settings → Library updates → Sources.
app.library["comics:series-a"].keep_updated = true
app.library["gallery:g1"].keep_updated = true
app:setSkipSourceInUpdates("mixed", true)
app:showTab("more")
app:open("options", { kind = "library_updates" })
local page = app:top()
check(H.strings(page):find("Sources", 1, true) and H.strings(page):find("No manga kept updated", 1, true) == nil,
    "Library updates settings list the sources:\n" .. H.strings(page))
H.tap(page, "Sources")
local list = app:top()
text = H.strings(list)
check(text:find("Stub gallery", 1, true) and text:find("Stub comics", 1, true) and not text:find("Stub mixed", 1, true),
    "only the sources of manga kept updated are listed:\n" .. text)
H.tap(list, "Stub comics")
check(app:skipsSourceInUpdates("comics"), "a tap on a source leaves it out")
H.tap(app:top(), "Stub comics")
check(not app:skipsSourceInUpdates("comics"), "and again includes it")
app:setSkipSourceInUpdates("mixed", false)

-- The source's long-press menu in Browse.
local shown
local real_menu = app.menu
app.menu = function(_, title, items) shown = { title = title, items = items } end
local Browse = dofile(root .. "/plugins/mangalibrary.koplugin/ui/browse.lua")
local toast = app.toast
app.toast = function() end
Browse.sourceMenu({ app = app, refresh = function() end }, app.sources.mixed)
local item
for _, it in ipairs(shown.items) do if it.text == "Skip in library updates" then item = it end end
check(item ~= nil, "the source menu offers to skip it in library updates")
item.callback()
check(app:skipsSourceInUpdates("mixed"), "the menu leaves the source out")
Browse.sourceMenu({ app = app, refresh = function() end }, app.sources.mixed)
item = nil
for _, it in ipairs(shown.items) do if it.text == "Include in library updates" then item = it end end
check(item ~= nil, "a left-out source offers to include it again")
item.callback()
check(not app:skipsSourceInUpdates("mixed"), "the menu includes the source again")
app.menu, app.toast = real_menu, toast

print("update_skip: " .. H.count .. " checks passed")
os.exit(0)
