-- Sleep screen setting: each choice, the NSFW override, and that KOReader's
-- own screensaver settings are never written.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-sleep-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp)
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local lfs = require("libs/libkoreader-lfs")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
local Sleep = dofile(root .. "/plugins/mangalibrary.koplugin/sleepscreen.lua")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
app.covers.start = function() end
app.queue._schedule = function() end

-- Assets: grayscale, the Glo's screen size (shown without scaling there).
for _, path in ipairs({ Sleep.LOGO, Sleep.NAME }) do
    check(lfs.attributes(path, "mode") == "file", "asset exists: " .. path)
    local bb = require("ui/renderimage"):renderImageFile(path, false)
    check(bb and bb:getWidth() == 758 and bb:getHeight() == 1024, "asset is 758x1024: " .. path)
    bb:free()
end

local Screensaver = require("ui/screensaver")
local FileManager = require("apps/filemanager/filemanager")
local ReaderUI = require("apps/reader/readerui")
FileManager.instance = { bookinfo = { expandString = function(_, s) return s end } }
G_reader_settings:saveSetting("screensaver_type", "cover")
G_reader_settings:saveSetting("screensaver_img_background", "black")
G_reader_settings:makeFalse("screensaver_show_message")
local function snapshot()
    local out = {}
    for _, k in ipairs({ "screensaver_type", "screensaver_img_background", "screensaver_msg_background",
        "screensaver_show_message", "poweroff_screensaver_type" }) do out[k] = tostring(G_reader_settings:readSetting(k)) end
    return out
end
local before = snapshot()
local function setup(event)
    Screensaver:cleanup()
    Screensaver:setup(event, event and "Powered off" or nil)
    return Screensaver
end

local safe = app:entry("mangadex", { id = "safe", title = "Safe Manga", genres = { "Comedy" } }, true)
local adult = app:entry("mangadex", { id = "adult", title = "Adult Manga", genres = { "Romance", "Hentai" } }, true)
check(not Sleep.isNsfw(app, safe), "ordinary manga is not NSFW")
check(Sleep.isNsfw(app, adult), "adult genre is NSFW")
check(Sleep.isNsfw(app, { source = "x", manga = { nsfw = true } }), "manga flagged by its source (MangaDex rating)")
app.sources.adultsrc = { id = "adultsrc", nsfw = true }
check(Sleep.isNsfw(app, { source = "adultsrc", manga = {} }), "18+ source (extension/Suwayomi isNsfw)")
app.sources.adultsrc = nil

-- Not in KomaHon: KOReader's own choice.
local ss = setup()
check(Sleep.mode(app) == nil and ss.screensaver_type ~= "disable" and ss.screensaver_type ~= "message",
    "outside KomaHon the sleep screen is KOReader's")

app:showTab("library")
check(app:pref("sleep_screen") == "page", "default is the current page")
ss = setup()
check(ss.screensaver_type == "random_image" and ss.image_file == Sleep.LOGO and ss.show_message
    and ss.screensaver_background == "white", "page, on a menu or list screen: the logo, with the message")
local expect = {
    logo = { type = "random_image", file = Sleep.LOGO },
    name = { type = "random_image", file = Sleep.NAME },
    text = { type = "message" },
}
for mode, want in pairs(expect) do
    app:setPref("sleep_screen", mode)
    for _, event in ipairs({ false, "poweroff" }) do
        ss = setup(event or nil)
        check(ss.screensaver_type == want.type and ss.image_file == want.file and ss.image == nil
            and ss.show_message and ss.screensaver_background == "white" and ss.overlay_message == nil,
            mode .. " sleep screen" .. (event and " (power off)" or ""))
    end
end

-- NSFW override: the manga page of an adult manga, and a chapter in the reader.
app:setPref("sleep_screen", "page")
app:open("manga", { entry = safe })
check(Sleep.mode(app) == "logo", "manga page without a cached cover: the logo")
local cover = tmp .. "/cover.png"
require("ffi/blitbuffer").new(40, 60, require("ffi/blitbuffer").TYPE_BB8):writePNG(cover)
local coverPath = app.coverPath
app.coverPath = function(_, e) return e == safe and cover or nil end
ss = setup()
check(ss.screensaver_type == "random_image" and ss.image_file == cover and ss.screensaver_background == "white",
    "manga page: that manga's cover")
app:pop()
app:open("manga", { entry = adult })
ss = setup()
check(ss.screensaver_type == "random_image" and ss.image_file == Sleep.LOGO, "NSFW manga page: the logo")
check(setup("poweroff").image_file == Sleep.LOGO, "NSFW manga page: the logo on power off")
app.coverPath = function() return cover end
app:setPref("sleep_screen", "page_always")
check(setup().image_file == cover, "'Always the current page': an NSFW manga page shows its cover")
app:setPref("sleep_screen", "page")
app.coverPath = coverPath
app:setPref("sleep_screen", "text")
check(setup().screensaver_type == "message", "other choices hide the page already")
app:setPref("sleep_screen", "page")
app:closeAll()
local key = app:entryKey(adult)
app.reading = { key = key, chapter_id = "1", path = tmp .. "/adult.cbz" }
ReaderUI.instance = { document = { file = tmp .. "/adult.cbz" }, bookinfo = FileManager.instance.bookinfo }
check(Sleep.mode(app) == "logo" and setup().image_file == Sleep.LOGO, "NSFW chapter in the reader: the logo")
app:setPref("sleep_screen", "page_always")
check(Sleep.mode(app) == "page" and setup().screensaver_type == "disable", "'Always the current page': the page stays even when flagged 18+")
app:setPref("sleep_screen", "page")
app.reading.key = app:entryKey(safe)
check(Sleep.mode(app) == "page" and setup().screensaver_type == "disable", "ordinary chapter: the page stays")
ReaderUI.instance.document.file = tmp .. "/some-book.epub"
check(Sleep.mode(app) == nil, "an ordinary book in the reader keeps KOReader's sleep screen")
ReaderUI.instance, app.reading = nil, nil

-- KOReader's settings were never touched.
local after = snapshot()
for k, v in pairs(before) do check(after[k] == v, "KOReader setting unchanged: " .. k) end

-- The setting page lists the four choices.
app:showTab("more")
app:open("options", { kind = "settings" })
local row
for _, r in ipairs(app:top().rows or {}) do if r.title == "Sleep screen" then row = r end end
check(row and row.subtitle == "Current page", "Sleep screen row in settings")
row.cb()
check(app:top().kind == "choice" and #app:top().rows == 5, "five sleep screen choices")
for _, r in ipairs(app:top().rows) do if r.title == "Name only" then r.cb() end end
check(app:pref("sleep_screen") == "name" and app:top().kind == "settings", "picking a choice saves it")
app:closeAll()
Screensaver:cleanup()

app.queue:stop()
print("Sleep screen tests passed: " .. checks .. " checks")
os.exit(0)
