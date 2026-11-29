-- Sleep screen choices (Settings → Reader → Sleep screen) and the NSFW
-- override, as KOReader's Screensaver draws them.
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local app = PLUGIN.app
local cover = "/tmp/mangalibrary-shot/cover.png"
local bb = Blitbuffer.new(400, 580, Blitbuffer.TYPE_BB8)
bb:fill(Blitbuffer.gray(0.25))
bb:paintRect(40, 60, 320, 80, Blitbuffer.COLOR_WHITE)
bb:writePNG(cover)
app.covers.path = function() return cover end
app.covers.start = function() end
app.queue._schedule = function() end
local chapters = {}
for c = 1, 30 do chapters[c] = { id = "c" .. c, number = c, title = "Chapter " .. c } end
local function manga(id, title, genres)
    local e = app:entry("mangadex", { id = id, title = title, author = "Author", status = "ongoing",
        cover_url = "https://example.org/" .. id .. ".jpg", genres = genres,
        description = "A synthetic description so the manga page looks like one." }, true)
    e.chapters, e.read = chapters, { c1 = true, c2 = true }
    return e
end
local safe = manga("safe", "Yotsuba&!", { "Comedy", "Slice of Life" })
local adult = manga("adult", "An 18+ title", { "Romance", "Hentai" })

local Screensaver = require("ui/screensaver")
local FileManager = require("apps/filemanager/filemanager")
FileManager.instance = FileManager.instance or { bookinfo = { expandString = function(_, s) return s end } }
local function sleep(name, event)
    Screensaver:setup(event, event and "Powered off" or nil)
    Screensaver:show()
    UIManager:forceRePaint()
    shot(name)
    Screensaver:close_widget()
    Screensaver:cleanup()
    UIManager:forceRePaint()
end

app:showTab("library")
app:open("manga", { entry = safe })
for _, mode in ipairs({ "page", "logo", "name", "text" }) do
    app:setPref("sleep_screen", mode)
    sleep("sleep_" .. mode)
end
app:setPref("sleep_screen", "page")
sleep("sleep_page_poweroff", "poweroff")
app:pop()
app:open("manga", { entry = adult })
sleep("sleep_page_nsfw")
app:open("options", { kind = "settings" })
local s = app:top()
for _, r in ipairs(s.rows or {}) do if r.title == "Sleep screen" then r.cb() end end
UIManager:forceRePaint()
shot("sleep_setting")
