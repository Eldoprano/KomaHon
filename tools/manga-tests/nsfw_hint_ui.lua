-- "N more hidden (18+)" rows (ui/browse.lua Extensions and Sources,
-- ui/globalsearch.lua) with real KOReader widgets: the count (only what the
-- 18+ filter hides, after the language filter), Show turns show_nsfw on and
-- lists them, and the row appears only on the first 3 visits of each list,
-- never again (turning 18+ on and off does not reset it). Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)

local TMP = "/tmp/mangalibrary-nsfw-hint-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.extensions.checkUpdates = function() end -- no network
app.online = function(_, fn) return fn() end

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end

local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end
-- Tap the drawn label `text` like a finger would (the last hit wins).
local function tap(screen, text)
    local at
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and op.widget.text == text then at = op end
    end
    assert(at, "no '" .. text .. "' on screen")
    local x, y = at.x + 2, at.y + 2
    for i = #screen.hits, 1, -1 do
        local h = screen.hits[i]
        if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + h.h and h.tap then return h.tap() end
    end
    error("'" .. text .. "' is not tappable")
end
local function seen(list) return ((app:pref("nsfw_hint_seen") or {})[list]) or 0 end
local function hint_rows(rows)
    local found = {}
    for i, r in ipairs(rows) do if r.nsfw_hint then found[#found + 1] = { row = r, index = i } end end
    return found
end

app:setPref("browse_langs", { en = true })
app:setPref("show_nsfw", false)

-- ------------------------------------------------------------- Extensions
local function ext(id, lang, nsfw, extra)
    local e = { id = id, name = id, lang = lang, version = "1", nsfw = nsfw, origin = "suwayomi" }
    for k, v in pairs(extra or {}) do e[k] = v end
    return e
end
local EXTS = {
    ext("Comix", "en", true), ext("Other18", "en", true), ext("Third18", "en", true),
    ext("Japanese18", "ja", true),                    -- language filter wins: not counted
    ext("Installed18", "en", true, { installed = true }), -- installed: not hidden, not counted
    ext("Safe1", "en", false), ext("Safe2", "en", false),
}
app.extensions.list = function() return EXTS end
local function open_extensions()
    app:showTab("browse", { tab = 2 })
    local b = app:top()
    b:refresh()
    return b
end

local b = open_extensions()
local rows = b:extensionRows()
local hints = hint_rows(rows)
check(#hints == 1 and hints[1].row.nsfw_hint == 3 and hints[1].row.title == "3 more hidden (18+)",
    "one hint row counting the 3 hidden English 18+ extensions")
-- Near the top (first page), right below the Extension repos row: the
-- available list can be hundreds of rows long.
check(hints[1].index == 3 and rows[1].icon == "search" and rows[2].title == "Extension repos", "hint row right below Extension repos (search box first)")
for _ = 1, 200 do EXTS[#EXTS + 1] = ext("Filler" .. _, "en", false) end
b:refresh()
check(b.page == 1 and strings(b):find("3 more hidden (18+)", 1, true), "hint on the first page of a long list")
for _ = 1, 200 do table.remove(EXTS) end
check(strings(b):find("3 more hidden (18+)", 1, true), "hint drawn")
for _ = 1, 4 do b:refresh() end
b:goPage(2)
check(seen("extensions") == 1, "redraws and page flips are one visit")
b.page = 1; b:refresh()
tap(b, "Show")
check(app:pref("show_nsfw") == true, "Show turns 18+ sources on")
local listed = strings(b)
check(listed:find("Comix", 1, true) and listed:find("Third18", 1, true) and not listed:find("more hidden", 1, true),
    "after Show the 18+ extensions are listed and the hint is gone")
check(not listed:find("Japanese18", 1, true), "language filter still applies")
-- The ⋮ menu toggle turns it off again; the hint count is not reset.
app:setPref("show_nsfw", false)
b:refresh()
check(strings(b):find("3 more hidden (18+)", 1, true) and seen("extensions") == 1, "same visit: hint back, not counted again")
b = open_extensions()
check(seen("extensions") == 2 and strings(b):find("more hidden", 1, true), "visit 2 shows the hint")
b = open_extensions()
check(seen("extensions") == 3 and strings(b):find("more hidden", 1, true), "visit 3 shows the hint")
b = open_extensions()
check(seen("extensions") == 3 and not strings(b):find("more hidden", 1, true) and #hint_rows(b:extensionRows()) == 0,
    "visit 4: no hint, never again")
app:setPref("show_nsfw", true); app:setPref("show_nsfw", false)
b = open_extensions()
check(not strings(b):find("more hidden", 1, true), "toggling 18+ does not bring it back")

-- Nothing hidden: no row and the visit is not used up.
app:setPref("nsfw_hint_seen", nil)
EXTS = { ext("Safe1", "en", false) }
b = open_extensions()
check(#hint_rows(b:extensionRows()) == 0 and seen("extensions") == 0, "nothing hidden: no row, no visit counted")
EXTS = { ext("Comix", "en", true) }
b:refresh()
check(#hint_rows(b:extensionRows()) == 1 and seen("extensions") == 1, "counted once something is hidden")

-- ---------------------------------------------------------------- Sources
local function src(id, lang, nsfw)
    return { id = id, name = id, lang = lang, nsfw = nsfw,
        search = function() return { items = { { id = id .. "-1", title = id .. " result" } } } end }
end
local SOURCES = { src("SafeSource", "en", false), src("AdultA", "en", true), src("AdultB", "en", true), src("AdultJa", "ja", true) }
app.sourceList = function() return SOURCES end
app:setPref("show_nsfw", false)
local function open_sources()
    app:showTab("browse", { tab = 1 })
    local s = app:top()
    s:refresh()
    return s
end
b = open_sources()
hints = hint_rows(b:sourceRows())
check(#hints == 1 and hints[1].row.nsfw_hint == 2, "Sources: 2 hidden English 18+ sources")
check(hints[1].index == 1, "Sources: hint is the first row")
check(seen("sources") == 1 and seen("extensions") == 1, "visits counted per list")
check(strings(b):find("2 more hidden (18+)", 1, true) and not strings(b):find("AdultA", 1, true), "Sources hint drawn")
tap(b, "Show")
check(app:pref("show_nsfw") and strings(b):find("AdultA", 1, true) and not strings(b):find("more hidden", 1, true),
    "Sources: Show lists them")
app:setPref("show_nsfw", false)
-- Switching tabs is a visit too.
b.tab, b.nsfw_hint = 2, nil; b:refresh()
b.tab, b.nsfw_hint = 1, nil; b:refresh()
check(seen("sources") == 2, "tab switch back to Sources is a new visit")
open_sources(); open_sources()
check(seen("sources") == 3, "visit counter stops at 3")
b = open_sources()
check(#hint_rows(b:sourceRows()) == 0 and not strings(b):find("more hidden", 1, true), "Sources: no hint after 3 visits")

-- ---------------------------------------------------------- Global search
local function open_search()
    local g = app:open("globalsearch", { query = "x" })
    g:refresh()
    return g
end
local g = open_search()
check(#g.order == 1 and #g.hidden_nsfw == 2, "global search leaves out 2 English 18+ sources")
check(strings(g):find("2 more hidden (18+)", 1, true), "global search hint drawn")
check(seen("globalsearch") == 1, "global search visit counted")
g:refresh(); g:refresh()
check(seen("globalsearch") == 1, "global search redraws are one visit")
tap(g, "Show")
check(app:pref("show_nsfw") == true, "global search Show turns 18+ on")
check(#g.order == 3 and g.results.AdultA and g.results.AdultB and not g.results.AdultJa, "hidden sources added to the search")
check(g.results.AdultA.state == "done" and g.results.SafeSource.state == "done", "they are searched, earlier results kept")
check(not strings(g):find("more hidden", 1, true) and strings(g):find("AdultA", 1, true), "results shown, hint gone")
app:pop()
app:setPref("show_nsfw", false)
open_search(); app:pop(); g = open_search()
check(seen("globalsearch") == 3 and strings(g):find("more hidden", 1, true), "global search visit 3")
app:pop(); g = open_search()
check(seen("globalsearch") == 3 and not strings(g):find("more hidden", 1, true), "global search: no hint after 3 visits")

print("nsfw hint checks passed: " .. count)
