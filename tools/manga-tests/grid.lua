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
print("Grid smoke passed: native render, pagination, tap zones, close, background cover cache")
