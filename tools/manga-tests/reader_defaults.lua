-- How a manga opens in the reader: the defaults under Settings → Reader
-- ("Default fit and rotation") for manga without their own choice, and a
-- manga's own fit and rotation (reader menu: Fit, Rotate) over them. Real
-- ReaderUI and MuPDF in the SDL runtime. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local TMP = "/tmp/mangalibrary-reader-defaults-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/books")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Screen = Device.screen
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")

local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local app = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }.app
local HERE = app.HERE
app.covers.start = function() end
app.queue._schedule = function() end
app.queue._save = function() end
app.queue.start = function() end
app.message = function() end
local Reading = dofile(HERE .. "reading.lua")
local Zip = dofile(HERE .. "zip.lua")

local checks = 0
local function check(cond, msg)
    if not cond then print("FAIL: " .. msg); io.stdout:flush(); os.exit(1) end
    checks = checks + 1
end
local function later(t, fn)
    UIManager:scheduleIn(t, function()
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then print("FAIL: " .. err); io.stdout:flush(); os.exit(1) end
    end)
end

local function make_cbz(path)
    local entries = {}
    for i = 1, 3 do
        local bb = Blitbuffer.new(300, 450, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        bb:paintRect(20, 20 + i * 40, 260, 30, Blitbuffer.COLOR_BLACK)
        local p = TMP .. string.format("/p%02d.png", i)
        bb:writePNG(p)
        bb:free()
        entries[i] = { path = p, name = string.format("%04d.png", i) }
    end
    Zip.write(path, entries)
end
local function manga(id)
    local entry = app:entry("mangadex", { id = id, title = "Manga " .. id }, true)
    local chapter = { id = id .. "-c1", number = 1, title = "Chapter 1" }
    entry.chapters = { chapter }
    local path = TMP .. "/books/" .. id .. ".cbz"
    make_cbz(path)
    entry.downloads = { [chapter.id] = { path = path, title = "Chapter 1", number = 1 } }
    app:setFavorite(entry, true)
    return entry, chapter
end
local plain, plain_ch = manga("plain")
local own, own_ch = manga("own")

local function landscape() return Screen:getRotationMode() % 2 == 1 end
local function reader() return require("apps/reader/readerui").instance end
local function settings_row(title)
    app:open("options", { kind = "settings" })
    local screen = app:top()
    local found
    for _, r in ipairs(screen.rows or {}) do if r.title == title then found = r end end
    return found, screen
end

-- Something stays on screen while no reader is open (UIManager:run ends
-- when nothing is shown).
UIManager:show(require("ui/widget/infomessage"):new{ text = "reader defaults test" })

-- Out of the box: the whole page, upright.
check(app:pref("reader_fit") == "page" and app:pref("reader_rotate") == false, "defaults: fit page, not rotated")
local row = settings_row("Default fit and rotation")
check(row and row.subtitle == "Fit page", "Settings shows the default: " .. tostring(row and row.subtitle))
app:closeAll()
check(not landscape(), "the screen starts upright")
Reading.open(app, plain, plain_ch, plain.downloads[plain_ch.id])
later(2, function()
    local ui = reader()
    check(ui and ui.view.zoom_mode == "page" and not landscape(), "no choice: whole page, upright")
    ui:onClose()
    later(0.5, function()
        -- The author's favourite: rotated, fitted to the width.
        local choice = settings_row("Default fit and rotation")
        choice.cb()
        local picker = app:top()
        local spec = picker.spec
        check(spec and spec.set, "the row opens a choice")
        local labels = {}
        for _, o in ipairs(spec.options) do labels[#labels + 1] = o.label end
        check(table.concat(labels, "|") == "Fit page|Fit width|Fit page, rotated|Fit width, rotated",
            "four choices: " .. table.concat(labels, "|"))
        spec.set("width_rotated")
        check(app:pref("reader_fit") == "width" and app:pref("reader_rotate") == true, "saved as two prefs")
        check(spec.get() == "width_rotated", "and read back")
        app:closeAll()
        check(settings_row("Default fit and rotation").subtitle == "Fit width, rotated", "Settings shows the new default")
        app:closeAll()
        -- A manga with its own choice keeps it.
        own.reader_fit, own.reader_rotate = "page", false
        app:save(own)

        Reading.open(app, plain, plain_ch, plain.downloads[plain_ch.id])
        later(2, function()
            ui = reader()
            check(ui.view.zoom_mode == "pagewidth" and landscape(), "no choice of its own: the new default (width, rotated), got "
                .. tostring(ui.view.zoom_mode) .. " rotation " .. Screen:getRotationMode())
            ui:onClose()
            later(0.5, function()
                Reading.open(app, own, own_ch, own.downloads[own_ch.id])
                later(2, function()
                    ui = reader()
                    check(ui.view.zoom_mode == "page" and not landscape(), "its own choice wins: whole page, upright")
                    -- The reader menu's Fit and Rotate change this manga, not the defaults.
                    Reading.showMenu(app, ui)
                    local menu
                    for _, w in ipairs(UIManager._window_stack) do
                        if w.widget.name == "mangalibrary_readermenu" then menu = w.widget end
                    end
                    check(menu and menu.fit_label == "Fit page", "menu shows this manga's fit")
                    menu.on_fit()
                    check(own.reader_fit == "width" and ui.view.zoom_mode == "pagewidth", "Fit: this manga fits the width now")
                    menu.on_rotate()
                    check(own.reader_rotate == true and landscape(), "Rotate: this manga is rotated now")
                    menu.on_rotate()
                    check(own.reader_rotate == false and not landscape(), "Rotate again: upright")
                    check(app:pref("reader_fit") == "width" and app:pref("reader_rotate") == true, "defaults unchanged")
                    menu:dismiss()
                    -- The other manga still follows the defaults.
                    plain.reader_fit, plain.reader_rotate = nil, nil
                    check(Reading.fit(app, plain) == "width" and Reading.rotated(app, plain) == true, "the other manga: defaults")
                    check(Reading.fit(app, own) == "width" and Reading.rotated(app, own) == false, "this manga: its own")
                    ui:onClose()
                    print("reader defaults: " .. checks .. " checks passed")
                    io.stdout:flush()
                    os.exit(0)
                end)
            end)
        end)
    end)
end)
UIManager:scheduleIn(30, function() print("FAIL: timed out"); io.stdout:flush(); os.exit(1) end)
UIManager:run()
