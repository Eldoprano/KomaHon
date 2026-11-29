-- Exercise real ReaderUI and MuPDF CBZ provider in the official SDL runtime.
local root = assert(arg[1], "Pass repository root")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-reader-native-settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Reader = dofile(root .. "/plugins/mangalibrary.koplugin/reader.lua")
local Zip = dofile(root .. "/plugins/mangalibrary.koplugin/zip.lua")
local Volume = dofile(root .. "/plugins/mangalibrary.koplugin/volume.lua")
local lfs = require("libs/libkoreader-lfs")
local source = root .. "/resources/koreader.png"
local dir = os.tmpname() .. "-mangalibrary-reader-native"
assert(lfs.mkdir(dir))
local chapter1, chapter2 = dir .. "/Chapter 1.cbz", dir .. "/Chapter 2.cbz"
Zip.write(chapter1, { { name = "0001.png", path = source } })
Zip.write(chapter2, { { name = "0001.png", path = source },
    { name = "0002.png", path = source } })
local path = Volume.build({ { path = chapter1, label = "Chapter 1" },
    { path = chapter2, label = "Chapter 2" } }).path
assert(Reader.open(path, "Chapter 2"))
local ready = false
UIManager:scheduleIn(2, function()
    local ui = require("apps/reader/readerui").instance
    assert(ui and ui.document and ui.document.file == path,
        "CBZ reader did not open")
    assert(ui.zooming.zoom_mode == "page" and ui.disable_double_tap == false,
        "Manga reading profile was not applied")
    assert(require("device").input.disable_double_tap == false,
        "Device double-tap recognition was not enabled")
    assert(ui.paging.current_page == 2, "Volume did not start at selected chapter")
    assert(ui._zones.mangalibrary_previous_page and ui._zones.mangalibrary_zoom_toggle,
        "Manga touch zones were not installed")
    ready = true
    ui:onClose()
    UIManager:quit()
end)
UIManager:scheduleIn(8, function() error("Native CBZ reader timed out") end)
UIManager:run()
assert(ready)
print("Native CBZ reader passed: real MuPDF volume open, chapter seek, page fit and touch zones")
