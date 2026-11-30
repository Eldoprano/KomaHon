-- Screenshot harness: renders plugin screens headless and writes PNGs.
-- EMULATE_READER_W=758 EMULATE_READER_H=1024 SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv shot.lua <repo> <scenario.lua>
local root = assert(arg[1], "Pass repository root")
local scenario = arg[2]
os.execute("rm -rf /tmp/mangalibrary-shot && mkdir -p /tmp/mangalibrary-shot")
os.remove("settings/mangalibrary.lua"); os.remove("settings/mangalibrary.lua.old")
os.execute("rm -rf settings/mangalibrary-chapters settings/mangalibrary-library")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-shot/settings.lua")
G_defaults = require("luadefaults"):open()
local Device = require("device")
require("document/canvascontext"):init(Device)
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
_G.SHOT_DIR = root .. "/tools/manga-tests/shots"
local shots = 0
function _G.shot(name)
    UIManager:forceRePaint()
    local path = SHOT_DIR .. "/" .. name .. ".png"
    Device.screen.bb:writePNG(path)
    shots = shots + 1
    print("SHOT " .. path); io.stdout:flush()
end
-- Never the real KomaHon server: a made-up default server, and what it
-- "listed" (sources, extensions, repos) is put in the settings below, so
-- screens look like a device that has been online once.
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", "https://komahon.example.org", 0)
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
_G.PLUGIN = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
do
    local app = PLUGIN.app
    -- The source the scenarios' manga belong to (Mihon's MangaDex id).
    _G.SRC = "suwayomi:2499283573021220255"
    local function src(id, name, lang, nsfw)
        return { id = id, name = name, display_name = name .. " (" .. lang:upper() .. ")", lang = lang, nsfw = nsfw or false,
            supports_latest = true, extension = name, extension_version = "1.4.12" }
    end
    app.settings:saveSetting("suwayomi_sources", { src("2499283573021220255", "MangaDex", "en"),
        src("2131019126180322627", "Weeb Central", "en"), src("2528986671771677900", "Mangakakalot", "en"),
        src("8448310129093543312", "MangaPill", "en"), src("5098537545549490547", "MangaDex", "de") })
    local exts = {}
    local function ext(name, lang, installed, has_update, nsfw)
        exts[#exts + 1] = { pkgName = "ext." .. lang .. "." .. name:lower():gsub("%W", ""), name = name, lang = lang,
            version = "1.4.12", installed = installed, has_update = has_update or false, nsfw = nsfw or false,
            repo = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json" }
        exts[#exts].pkg = exts[#exts].pkgName
    end
    ext("MangaDex", "all", true); ext("Weeb Central", "en", true); ext("Mangakakalot", "en", true); ext("MangaPill", "en", true)
    for _, name in ipairs({ "Asura Scans", "Comick", "Flame Comics", "MangaFire", "Manganato", "MangaKatana", "Toonily", "Webtoons.com" }) do
        ext(name, name == "Webtoons.com" and "all" or "en", false, false, name == "Toonily")
    end
    for _, name in ipairs({ "Japscan", "Scan-Manga" }) do ext(name, "fr", false) end
    app.extensions:storeSuwayomiExtensions(exts)
    app.settings:saveSetting("suwayomi_repos", { { url = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json", name = "Keiyoushi" } })
    app.settings:saveSetting("repo_index_checked", os.time() - 1500)
    app:loadSources()
    -- Screenshots never ask a server.
    app.extensions.checkUpdates = function() return false end
end
if scenario then dofile(scenario) else
    PLUGIN:home(); shot("home")
end
print("shots: " .. shots)
os.exit(0)
