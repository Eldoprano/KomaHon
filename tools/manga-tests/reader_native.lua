-- Exercise real ReaderUI and MuPDF CBZ provider in the official SDL runtime.
local root = assert(arg[1], "Pass repository root")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-reader-native-settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Reader = dofile(root .. "/plugins/mangalibrary.koplugin/reader.lua")
local lfs = require("libs/libkoreader-lfs")
local source = root .. "/resources/koreader.png"
local dir = os.tmpname() .. "-mangalibrary-reader-native"
assert(lfs.mkdir(dir))
local path = dir .. "/Chapter 1.cbz"
dofile(root .. "/plugins/mangalibrary.koplugin/zip.lua").write(path,
    { { name = "0001.png", path = source }, { name = "0002.png", path = source }, { name = "0003.png", path = source } })
assert(Reader.open(path, 2))
local ready = false
UIManager:scheduleIn(2, function()
    local ui = require("apps/reader/readerui").instance
    assert(ui and ui.document and ui.document.file == path,
        "CBZ reader did not open")
    assert(ui.zooming.zoom_mode == "page" and ui.disable_double_tap == false,
        "Manga reading profile was not applied")
    assert(require("device").input.disable_double_tap == false,
        "Device double-tap recognition was not enabled")
    assert(ui.paging.current_page == 2, "Chapter did not start at the given page")
    assert(ui._zones.mangalibrary_previous_page and ui._zones.mangalibrary_zoom_toggle,
        "Manga touch zones were not installed")
    ready = true
    ui:onClose()
    UIManager:quit()
end)
UIManager:scheduleIn(8, function() error("Native CBZ reader timed out") end)
UIManager:run()
assert(ready)
print("Native CBZ reader passed: real MuPDF chapter open, start page, page fit and touch zones")
