-- Run with the extracted official Linux KOReader runtime, as in ui.lua.
local root = assert(arg[1], "Pass repository root")
local portrait = os.getenv("MANGA_GRID_PORTRAIT") == "1"
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-grid-smoke-settings-"
    .. (portrait and "portrait" or "default") .. ".lua")
G_defaults = require("luadefaults"):open()
if portrait then
    G_reader_settings:saveSetting("sdl_window", { width = 768, height = 1024 })
else
    G_reader_settings:saveSetting("sdl_window", { width = 600, height = 800 })
end
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Grid = dofile(root .. "/plugins/mangalibrary.koplugin/grid.lua")
local Cache = dofile(root .. "/plugins/mangalibrary.koplugin/covercache.lua")

local layout = Grid.layout(768, 1024)
assert(layout.columns == 3 and layout.rows == 2 and layout.page_size == 6)
assert(Grid.layout(758, 1024).columns == 3)
assert(Grid.layout(600, 800).columns == 3)
assert(Grid.layout(1200, 1024).columns == 3)
assert(Grid.layout(768, 1024, 99).columns == 3)
local list_layout = Grid.layout(758, 1024, nil, "list")
assert(list_layout.columns == 1 and list_layout.page_size >= 6)
local items = {}
for i = 1, 7 do
    items[i] = { title = "Manga " .. i, status = i .. " saved" }
end
items[1].cover_path = root .. "/resources/koreader.png"
local selected, selected_tab, closed, visible
local grid = Grid:new{
    title = "Library", items = items, tab = "Library",
    on_select = function(item) selected = item.title end,
    on_tab = function(tab) selected_tab = tab end,
    on_visible = function(page_items) visible = #page_items end,
    on_close = function() closed = true end,
}
UIManager:show(grid)
UIManager:forceRePaint()
local screenshot = os.getenv("MANGA_GRID_SCREENSHOT")
if screenshot then require("device").screen.bb:writePNG(screenshot) end
local perpage = grid.layout_info.page_size
assert(#grid.cards == perpage and #grid:visibleItems() == perpage)
grid:onTap(nil, { pos = { x = grid.cards[1].x + 20, y = grid.cards[1].y + 20 } })
assert(selected == "Manga 1")
grid:onNextPage()
UIManager:forceRePaint()
assert(grid.page == 2 and #grid.cards == 7 - perpage and visible == 7 - perpage)
grid:onPrevPage()
assert(grid.page == 1 and #grid.cards == perpage)
grid:onTap(nil, { pos = { x = grid.layout_info.width - 20,
    y = grid.layout_info.nav_y + 30 } })
assert(selected_tab == "Categories")
local cache = Cache.new("/tmp/mangalibrary-grid-smoke-cache")
assert(Cache.image_type(items[1].cover_path) == "png")
assert(cache:path("http://example.org/cover.jpg") == nil)
assert(cache:start({ { title = "No cover" } }))
local fetched = { cover_url = "https://example.org/" .. tostring({}):gsub("[^%w]", "") }
local copied = false
local background = Cache.new("/tmp/mangalibrary-grid-smoke-cache", function()
    if fetched.cover_path then
        copied = true
        UIManager:quit()
    end
end, function()
    return { download = function(_, _, path)
        local source = assert(io.open(root .. "/resources/koreader.png", "rb"))
        local target = assert(io.open(path, "wb"))
        assert(target:write(source:read("*a")))
        source:close()
        target:close()
    end }
end)
assert(background:start({ fetched }), "Cover worker could not start")
UIManager:scheduleIn(6, function() UIManager:quit() end)
UIManager:run()
assert(copied and background:path(fetched.cover_url) == fetched.cover_path,
    "Background cover was not published")
background:stop()

-- Library covers: offline thumbnail from a downloaded chapter, pinning into
-- keep/, and background batches that never repaint the screen.
do
    local Zip = dofile(root .. "/plugins/mangalibrary.koplugin/zip.lua")
    local dir = "/tmp/mangalibrary-cover-keep-" .. tostring({}):gsub("[^%w]", "")
    local cbz = dir .. "-chapter.cbz"
    Zip.write(cbz, { { name = "001.png", path = root .. "/resources/koreader.png" } })
    local updates, online = 0, false
    local cache = Cache.new(dir, function() updates = updates + 1 end, function()
        return { download = function(_, _, path)
            if not online then error("offline") end
            local source = assert(io.open(root .. "/resources/koreader.png", "rb"))
            local target = assert(io.open(path, "wb"))
            assert(target:write(source:read("*a")))
            source:close(); target:close()
        end }
    end)
    -- Drive the poller by hand: UIManager:run() returns at once when no
    -- widget is shown.
    local ffiutil = require("ffi/util")
    local function run_until(cond)
        local deadline = os.time() + 8
        while not cond() and os.time() <= deadline do
            ffiutil.usleep(200000)
            if cache.worker then
                UIManager:unschedule(cache.worker.poll)
                cache:_poll()
            end
        end
    end
    -- Offline: the first chapter page becomes the cover.
    local item = { cover_url = "https://example.invalid/a.jpg", cover_alt = "entry:a",
        cover_cbz = cbz, cover_keep = true }
    assert(cache:wants(item))
    assert(cache:start({ item }))
    run_until(function() return cache.worker == nil end)
    assert(item.cover_path and item.cover_path:find("/keep/", 1, true), "chapter thumbnail missing")
    assert(Cache.image_type(item.cover_path) == "jpg")
    assert(cache:path(item.cover_url, item.cover_alt) == item.cover_path)
    assert(updates == 1, "visible cover should repaint once")
    assert(not cache:wants(item), "failed URL must not be retried at once")
    -- Online again (failure window over): the real cover replaces it.
    cache.failed = {}
    -- A real failure is also remembered across restarts, with a longer wait.
    cache.fail_log = nil
    assert(not cache:wants(item), "a failure that counts waits for its backoff")
    for _, rec in pairs(cache:_log()) do rec.t = os.time() - 7 * 3600 end
    online = true
    assert(cache:wants(item))
    assert(cache:start({ item }))
    run_until(function() return cache.worker == nil end)
    assert(cache:realPath(item.cover_url) == item.cover_path and item.cover_path:find("/keep/", 1, true))
    -- A browse cover lands in the prunable folder, then moves to keep/ once
    -- the manga is in the library.
    local browse = { cover_url = "https://example.invalid/b.jpg" }
    -- After it arrives, the idle worker fills one library cover in the background.
    local later = { cover_url = "https://example.invalid/c.jpg", cover_keep = true }
    local asked = 0
    cache.backfill = function(limit)
        asked = asked + 1
        assert(limit == Cache.MAX_IMAGES)
        return asked == 1 and { later } or {}
    end
    local before = updates
    assert(cache:start({ browse }))
    run_until(function() return cache:realPath(later.cover_url) ~= nil and cache.worker == nil end)
    local bpath = cache:realPath(browse.cover_url)
    assert(bpath and not bpath:find("/keep/", 1, true), "browse cover should be prunable")
    assert(cache:realPath(later.cover_url):find("/keep/", 1, true), "background cover not kept")
    assert(updates == before + 1, "background batch must not repaint")
    assert(asked >= 1)
    browse.cover_keep = true
    browse.cover_path = nil
    cache:start({ browse })
    assert(browse.cover_path:find("/keep/", 1, true) and cache:realPath(browse.cover_url) == browse.cover_path)
    -- A batch stopped for the next page (or out of time) has not failed:
    -- the covers it did not get to are asked for again at once.
    cache.backfill = function() return {} end
    local slow = { cover_url = "https://example.invalid/slow.jpg" }
    local real_factory = cache.client_factory
    cache.client_factory = function()
        return { download = function() require("ffi/util").sleep(5); error("too slow") end }
    end
    assert(cache:start({ slow }))
    local other = { cover_url = "https://example.invalid/other.jpg" }
    cache.client_factory = real_factory
    assert(cache:start({ other })) -- stops the slow batch
    run_until(function() return cache.worker == nil and cache:realPath(other.cover_url) ~= nil end)
    assert(not cache:_failed(slow.cover_url), "a stopped batch must not mark its covers as failed")
    assert(cache:wants(slow), "the stopped cover is asked for again")
    cache:stop()
    os.execute("rm -rf '" .. dir .. "' '" .. cbz .. "'")
end
local went_back = false
grid.on_back = function()
    went_back = true
    UIManager:close(grid)
end
grid:onClose()
assert(went_back and closed)
grid:refresh()
local list = Grid:new{
    title = "Downloads", tab = "Downloads", layout_mode = "list",
    items = { { title = "Manga", subtitle = "Chapter 18", status = "Downloading 34/41" } },
}
UIManager:show(list)
UIManager:forceRePaint()
local list_screenshot = os.getenv("MANGA_GRID_LIST_SCREENSHOT")
if list_screenshot then require("device").screen.bb:writePNG(list_screenshot) end
assert(list.layout_info.columns == 1 and #list.cards == 1)
assert(#list.drawables >= 3, "List should draw manga, chapter and progress")
UIManager:close(list)
print("Grid smoke passed: native render, pagination, tap zones, close, background cover cache, kept covers, chapter thumbnails")
