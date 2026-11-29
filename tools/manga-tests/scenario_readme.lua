-- README screenshots with real covers: library grid, a manga page, and the
-- reader menu over a real page. Fetch the artwork first (it stays outside
-- the repository):
--   python3 tools/manga-tests/readme_assets.py
-- then run this through shot.lua (see AGENTS.md). Shots: readme_library,
-- readme_manga, readme_updates, readme_browse_ext, readme_downloads,
-- readme_settings, readme_reader_menu, readme_transition.
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local app = PLUGIN.app
local HERE = app.HERE
local Download = dofile(HERE .. "download.lua")
local Zip = dofile(HERE .. "zip.lua")

local ASSETS = os.getenv("KOMAHON_README_CACHE") or (os.getenv("HOME") .. "/.cache/komahon-readme")
local meta = rapidjson.load(ASSETS .. "/meta.json")
assert(meta, "Run tools/manga-tests/readme_assets.py first")
local root = "/tmp/mangalibrary-shot/Manga"
os.execute("mkdir -p '" .. root .. "'")
app.settings:saveSetting("download_dir", root)

local ORDER = { "ichigo", "nhk", "nichijou", "ykk", "sentoman", "koibumi" }
-- MangaDex has no English chapters for these two (licensed); number them.
local NUMBERED = { nichijou = 205, ykk = 142 }
-- How far each one is read, and the open / read titles.
local READ_UPTO = { ichigo = 2, nhk = 12, nichijou = 60, ykk = 142, sentoman = 20, koibumi = 30 }
local OPEN, READ_KEY, READ_CHAPTER, READ_PAGE = "nhk", "ichigo", "3", 4
-- New chapters for the Updates tab: the last n chapters of each, fetched
-- this many hours ago.
local UPDATES = { koibumi = { 3, 5 }, sentoman = { 1, 30 }, ichigo = { 2, 52 }, nichijou = { 1, 80 } }

-- Grayscale like the e-ink screen (colour covers are off by default).
local Device = require("device")
function _G.shot(name)
    UIManager:forceRePaint()
    local screen = Device.screen.bb
    local gray = Blitbuffer.new(screen:getWidth(), screen:getHeight(), Blitbuffer.TYPE_BB8)
    gray:blitFrom(screen)
    local path = SHOT_DIR .. "/" .. name .. ".png"
    gray:writePNG(path)
    gray:free()
    print("SHOT " .. path); io.stdout:flush()
end

local covers = {}
app.covers.path = function(_, url) return covers[url] end
app.covers.realPath = function(_, url) return covers[url] end
app.covers.start = function() end
app.covers.backfill = function() end
app.queue._save = function() end
app.queue.start = function() end
app.queue._schedule = function() end

local now = os.time()
local entries = {}
for i, key in ipairs(ORDER) do
    local m = meta[key]
    local url = "https://uploads.mangadex.org/covers/" .. m.id .. "/" .. m.cover_file .. ".512.jpg"
    covers[url] = ASSETS .. "/" .. key .. ".jpg"
    local chapters, seen = {}, {}
    if NUMBERED[key] then
        for c = 1, NUMBERED[key] do
            chapters[#chapters + 1] = { id = key .. c, title = "Chapter " .. c, number = c,
                date_upload = now - (NUMBERED[key] - c + 1) * 86400 * 7 }
        end
    else
        for _, c in ipairs(m.chapters) do
            local n = tonumber(c.chapter)
            if n and not seen[c.chapter] and not (c.external and c.external ~= rapidjson.null) then
                seen[c.chapter] = true
                local title = c.title ~= rapidjson.null and c.title or ""
                chapters[#chapters + 1] = { id = c.id, number = n,
                    title = "Chapter " .. c.chapter .. (title ~= "" and (": " .. title) or ""),
                    scanlator = c.group ~= rapidjson.null and c.group or nil,
                    date_upload = now - (#m.chapters - #chapters) * 86400 * 5 }
            end
        end
    end
    local read = {}
    for _, c in ipairs(chapters) do if c.number <= READ_UPTO[key] then read[c.id] = true end end
    local entry = app:entry("mangadex", { id = m.id, title = m.title, cover_url = url, author = m.author,
        status = m.status, description = m.description, genres = m.genres })
    entry.chapters, entry.read, entry.favorite, entry.date_added = chapters, read, true, now - i * 1000
    entry.fetched = {}
    for _, c in ipairs(chapters) do entry.fetched[c.id] = 0 end
    local new = UPDATES[key]
    if new then
        for j = #chapters - new[1] + 1, #chapters do
            entry.fetched[chapters[j].id] = now - new[2] * 3600
            chapters[j].date_upload = now - new[2] * 3600
        end
    end
    app:setFavorite(entry, true)
    entries[key] = entry
end

-- The chapter shown under the reader menu: the real page plus blank ones so
-- the page count matches the chapter.
local function reader_chapter()
    local entry = entries[READ_KEY]
    local chapter
    for _, c in ipairs(entry.chapters) do if tostring(c.number) == READ_CHAPTER then chapter = c end end
    local pages
    for _, c in ipairs(meta[READ_KEY].chapters) do if c.id == chapter.id then pages = c.pages end end
    local dir = "/tmp/mangalibrary-shot/readme-pages"
    os.execute("mkdir -p '" .. dir .. "'")
    local blank = dir .. "/blank.png"
    local bb = Blitbuffer.new(695, 1100, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE); bb:writePNG(blank); bb:free()
    local real = ASSETS .. "/" .. READ_KEY .. "-ch" .. READ_CHAPTER .. "-p" .. READ_PAGE
    local list = {}
    for p = 1, pages do
        local path = p == READ_PAGE and real or blank
        list[p] = { path = path, name = string.format("%04d.%s", p, Download.image_type(path, 32 * 1024 * 1024)) }
    end
    local final = Download.paths(root, "mangadex", entry.manga, chapter)
    os.execute("mkdir -p '" .. final:match("(.*)/") .. "'")
    Zip.write(final, list)
    entry.downloads = { [chapter.id] = { path = final } }
    entry.last_page = { [chapter.id] = READ_PAGE }
    return entry, chapter
end

-- A download queue over the same titles.
local function queue()
    local function item(id, key, n, fields)
        local e = entries[key]
        local c = e.chapters[#e.chapters - n]
        local it = { id = id, kind = "chapter", source_id = "mangadex", manga = e.manga,
            chapter = { id = c.id, title = c.title, number = c.number } }
        for k, v in pairs(fields) do it[k] = v end
        return it
    end
    app.queue.items = {
        item("1", "koibumi", 2, { status = "downloading", done = 23, total = 41 }),
        item("2", "koibumi", 1, { status = "queued", message = "Waiting" }),
        item("3", "koibumi", 0, { status = "queued", message = "Waiting" }),
        item("4", "sentoman", 0, { status = "failed", error = "HTTP 503 from the source; retry later" }),
        item("5", "ichigo", 1, { status = "done", path = root .. "/x.cbz" }),
    }
end

local function fail(err) print("FAIL " .. tostring(err)); io.stdout:flush(); os.exit(1) end
local function later(t, fn) UIManager:scheduleIn(t, function()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then fail(err) end
end) end

UIManager:nextTick(function()
    local ok, err = xpcall(function()
        app:setPref("library_display", "grid")
        app:showTab("library")
        shot("readme_library")
        app:open("manga", { entry = entries[OPEN] })
        shot("readme_manga")
        app:top():showAllChapters(true)
        shot("readme_all_chapters")
        app:top():showAllChapters(false)
        app:showTab("updates")
        shot("readme_updates")
        app:showTab("browse", { tab = 1 })
        local browse = app:top(); browse.tab = 2; browse:refresh()
        shot("readme_browse_ext")
        queue()
        app:open("downloads")
        shot("readme_downloads")
        -- Show the Kobo's folder, not the scratch one.
        app.settings:saveSetting("download_dir", "/mnt/onboard/Manga")
        app:open("options", { kind = "settings" })
        shot("readme_settings")
        app.settings:saveSetting("download_dir", root)
        app.queue.items = {}
        app:showTab("library")
        local entry, chapter = reader_chapter()
        app:openChapter(entry, chapter)
    end, debug.traceback)
    if not ok then fail(err) end
    later(2, function()
        local ui = require("apps/reader/readerui").instance
        assert(ui and ui.paging.current_page == READ_PAGE, "reader at page " .. READ_PAGE)
        dofile(HERE .. "reading.lua").showMenu(app, ui)
        UIManager:forceRePaint()
        shot("readme_reader_menu")
        UIManager:close(UIManager:getTopmostVisibleWidget())
        ui:handleEvent(require("ui/event"):new("GotoPage", ui.document:getPageCount()))
        later(1, function()
            ui:handleEvent(require("ui/event"):new("EndOfBook"))
            later(1, function()
                local top = UIManager:getTopmostVisibleWidget()
                assert(top and top.name == "mangalibrary_transition", "transition page shown")
                shot("readme_transition")
                UIManager:quit()
            end)
        end)
    end)
end)
UIManager:scheduleIn(60, function() fail("timeout") end)
UIManager:run()
