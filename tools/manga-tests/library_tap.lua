-- A tap on a library cover (ui/library.lua tapEntry, ui/kit.lua pressed,
-- app.lua toast), with real gesture events: a toast on the screen does not
-- swallow the tap, the cover is shown pressed before the manga page is
-- built, the kept library page has no mark left, and a second impatient tap
-- opens nothing on the manga page. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "library-tap")
local app, check = H.app, H.check
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local Geom = require("ui/geometry")

local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
Fake.install(app, "stub")
for i = 1, 4 do
    local chapters = {}
    for c = 30, 1, -1 do chapters[#chapters + 1] = { id = "c" .. c, number = c, title = "Chapter " .. c } end
    local entry = app:entry("stub", { id = "m" .. i, title = "Manga " .. i }, true)
    entry.chapters = chapters
    app:setFavorite(entry, true)
end
app:flush()
local opened_chapters = 0
app.openChapter = function() opened_chapters = opened_chapters + 1 end

local function tap_at(x, y)
    UIManager:sendEvent(Event:new("Gesture", { ges = "tap", pos = Geom:new{ x = x, y = y, w = 0, h = 0 }, time = 0 }))
end
-- Where the first cover is: the first hit that carries a library item.
local function first_cover(screen)
    for _, hit in ipairs(screen.hits) do
        if type(hit.data) == "table" and hit.data.entry then return hit end
    end
end
local function library()
    while #app.stack > 0 do app:pop() end
    app:showTab("library")
    local screen = app:top()
    check(screen.name == "mangalibrary_library", "the library is up")
    return screen, first_cover(screen)
end

for _, display in ipairs({ "grid", "list" }) do
    app:setPref("library_display", display)
    local lib, cover = library()
    if display == "list" then
        -- A list row: a full-width hit between the top bar and the pager.
        for _, hit in ipairs(lib.hits) do
            if not cover and hit.w == lib.m.w and hit.y > lib.m.top_h
                and hit.y < lib.m.h - lib.m.nav_h - lib.m.pager_h then cover = hit end
        end
    end
    check(cover ~= nil, display .. ": a manga to tap")
    local cx, cy = cover.x + math.floor(cover.w / 2), cover.y + math.floor(cover.h / 3)

    -- A toast is on the screen (a sync just ended, chapters were queued...).
    app:toast("3 chapter(s) queued")
    local function inverts()
        local n = 0
        for _, op in ipairs(lib.ops) do if op.kind == "invert" then n = n + 1 end end
        return n
    end
    local inverts_before, inverts_during, repaints, ops_before = inverts(), 0, 0, #lib.ops
    local real_open, real_repaint = app.open, UIManager.forceRePaint
    UIManager.forceRePaint = function(...) repaints = repaints + 1; return real_repaint(...) end
    local repaints_before_open
    app.open = function(self, module, args)
        repaints_before_open = repaints
        inverts_during = inverts()
        -- Another tap while it opens does not open it twice.
        if module == "manga" then lib:tapEntry(args.entry) end
        return real_open(self, module, args)
    end
    tap_at(cx, cy)
    app.open, UIManager.forceRePaint = real_open, real_repaint

    local top = app:top()
    check(top.name ~= "mangalibrary_library" and top.entry and #app.stack == 2,
        display .. ": the tap opens the manga although a toast was showing")
    check(inverts_during == inverts_before + 1 and repaints_before_open and repaints_before_open >= 1,
        display .. ": the cover is shown pressed before the manga page is built")
    check(inverts() == inverts_before and #lib.ops == ops_before, display .. ": no mark left on the kept library page")
    check(not lib.opening, display .. ": the library takes taps again")

    -- The impatient second tap lands on the manga page right away.
    check(top.tap_guard_until and top.tap_guard_until > require("socket").gettime(), display .. ": the new page ignores taps for a moment")
    local hits = 0
    for _, hit in ipairs(top.hits) do
        local tap = hit.tap
        if tap then hit.tap = function(...) hits = hits + 1; return tap(...) end end
    end
    for _, hit in ipairs(top.hits) do tap_at(hit.x + 1, hit.y + 1) end
    check(hits == 0 and opened_chapters == 0 and app:top() == top and #app.stack == 2,
        display .. ": a second tap opens nothing")
    -- A moment later the page takes taps as usual.
    top.tap_guard_until = require("socket").gettime() - 0.01
    tap_at(cx, cy)
    for _, hit in ipairs(top.hits) do
        if hits == 0 then tap_at(hit.x + 1, hit.y + 1) end
    end
    check(hits > 0, display .. ": taps work after that moment")
end

-- Selecting: a tap toggles the selection, nothing opens and nothing is marked.
local lib, cover = library()
app:setPref("library_display", "grid")
lib, cover = library()
lib:toggleSelect(cover.data.entry)
lib:tapEntry(cover.data.entry, { x = cover.x, y = cover.y, w = cover.w, h = cover.h })
check(app:top() == lib and next(lib.selected) == nil, "while selecting, a tap only toggles")

-- A toast never keeps a tap for itself, a message does.
local InfoMessage = require("ui/widget/infomessage")
local shown = {}
local real_show = UIManager.show
UIManager.show = function(self, widget, ...) shown[#shown + 1] = widget; return real_show(self, widget, ...) end
app:toast("Saved")
app:message("Read this")
UIManager.show = real_show
check(shown[1].toast == true and shown[1].timeout == 2, "a toast lets taps through and goes away by itself")
check(not shown[2].toast, "a message waits for its tap")
UIManager:close(shown[2])

print("library_tap: " .. H.count .. " checks passed")
os.exit(0)
