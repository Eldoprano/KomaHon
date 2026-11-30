-- Screens for: the "Opening Chapter N…" card, the page browser (grid from
-- the top-left, no ribbon), the Extensions tab with its 18+ hint and the
-- Extension repos page (Mihon repos of the Suwayomi server, KomaHon
-- servers, 18+ switch). Run through shot.lua (see AGENTS.md). Nothing
-- goes to the network: the Suwayomi server is example.org and never asked.
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local Event = require("ui/event")
local app = PLUGIN.app
local HERE = app.HERE
local Reading = dofile(HERE .. "reading.lua")
local Popup = dofile(HERE .. "ui/progresspopup.lua")
app.extensions.checkUpdates = function() end

local dir = "/tmp/mangalibrary-shot/Manga/Open"
os.execute("mkdir -p '" .. dir .. "'")
local function cbz(name, pages)
    local tmp = "/tmp/mangalibrary-shot/pages_" .. name:gsub("%s", "_")
    os.execute("mkdir -p " .. tmp)
    for p = 1, pages do
        local bb = Blitbuffer.new(600, 900, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        bb:paintRect(50, 40 + (p % 12) * 64, 500, 50, Blitbuffer.COLOR_BLACK)
        bb:writePNG(string.format("%s/%03d.png", tmp, p))
        bb:free()
    end
    local path = dir .. "/" .. name .. ".cbz"
    os.execute("cd " .. tmp .. " && zip -q -0 '" .. path .. "' *.png")
    return path
end
local entry = app:entry("mangadex", { id = "op", title = "Open Test" })
entry.chapters = { { id = "c11", title = "Chapter 11", number = 11 }, { id = "c12", title = "Chapter 12", number = 12 } }
entry.downloads = { c11 = { path = cbz("Chapter 11", 30) } }
app:setFavorite(entry, true)

local function later(t, fn) UIManager:scheduleIn(t, function()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then print("FAIL " .. err); io.stdout:flush(); os.exit(1) end
end) end

local function extensions()
    -- Suwayomi connected (example.org), its repo list read before, and a
    -- long extension list with 18+ ones.
    app.settings:saveSetting("suwayomi", { url = "http://example.org:4567" })
    app.settings:saveSetting("suwayomi_repos", {
        { url = "https://example.org/keiyoushi/index.min.json", name = "Keiyoushi" },
        { url = "https://example.org/yuzono/index.min.json", name = "Yūzōnō" },
        { url = "https://example.org/cursed/index.min.json" } })
    local list = {}
    for i = 1, 60 do
        list[#list + 1] = { pkgName = "ext.en.a" .. i, name = string.format("English source %02d", i), lang = "en",
            version = "1.4." .. i, nsfw = (i % 4 == 0), repo = "https://example.org/keiyoushi/index.min.json" }
    end
    app.extensions:storeSuwayomiExtensions(list)
    app:setPref("browse_langs", { en = true })
    app:setPref("show_nsfw", false)
    app:setPref("nsfw_hint_seen", nil)
    app:showTab("browse", { tab = 2 })
    shot("open_ext_hint")
    -- Offline: the page shows the list read last time (no request).
    local isOnline = app.isOnline
    app.isOnline = function() return false end
    app.extensions.refreshSuwayomiRepos = function() error("no network in this scenario") end
    app:open("options", { kind = "repos" })
    shot("open_ext_repos")
    app.isOnline = isOnline
    local s = app:top()
    if s.goPage then s:goPage(2); shot("open_ext_repos_p2") end
end

UIManager:nextTick(function()
    extensions()
    app:closeAll()
    app:showTab("library")
    app:open("manga", { entry = entry })
    -- Read online: the card while the first pages load…
    local p = Popup.show{ title = "Downloading Chapter 12", detail = "Page 1 of 18" }
    p:update("Page 1 of 18", 1 / 18)
    shot("open_01_card_waiting")
    -- …and once the reader is being opened.
    p:update("Opening…", 1)
    p:dismiss()
    if Reading.showOpening then Reading.showOpening(app, entry.chapters[2]) end
    shot("open_02_card_opening")
    if Reading.openDone then Reading.openDone(app) else p:dismiss(true) end
    UIManager:forceRePaint()
    -- A downloaded chapter: the card shows until the reader is up.
    app:openChapter(entry, entry.chapters[1])
    shot("open_03_card_downloaded")
    later(2.5, function()
        local ui = require("apps/reader/readerui").instance
        ui:handleEvent(Event:new("GotoPage", 14))
        Reading.showPages(app, ui)
        later(2.5, function()
            shot("open_04_pages_p14")
            app.reading.page_browser:onClose()
            ui:handleEvent(Event:new("GotoPage", 1))
            Reading.showPages(app, ui)
            later(2.5, function()
                shot("open_05_pages_p1")
                app.reading.page_browser:onClose()
                print("open scenario done"); io.stdout:flush()
                UIManager:quit()
            end)
        end)
    end)
end)
UIManager:run()
