-- Phone login screens (ui/tracker_login.lua) for shot.lua. No network: the
-- session is filled in by hand. Run with MANGA_LIBRARY_LOGIN_URL set, e.g.
--   MANGA_LIBRARY_LOGIN_URL=https://example.org/api/komahon/login EMULATE_READER_W=758 EMULATE_READER_H=1024 \
--   SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv $REPO/tools/manga-tests/shot.lua $REPO $REPO/tools/manga-tests/scenario_phone_login.lua
local app = PLUGIN.app
local Trackers = dofile(app.HERE .. "trackers/init.lua")
app:showTab("library")
local s = app:open("tracker_login", { tracker = Trackers.get("anilist"), no_autostart = true })
assert(s.mode == "phone", "set MANGA_LIBRARY_LOGIN_URL to an https address")
s:refresh(); shot("phone_01_idle")
s.session = { id = string.rep("x", 40), code = "K7Q4-M2PX", url = "https://example.org/api/komahon/login/K7Q4M2PX",
    page = "https://example.org/api/komahon/login", expires_in = 600, interval = 3, deadline = os.time() + 540 }
s.phase, s.opened = "waiting", false
s:refresh(); shot("phone_02_waiting")
s.opened = true
s:refresh(); shot("phone_03_opened")
s.phase = "finishing"
s:refresh(); shot("phone_04_finishing")
s.phase, s.session, s.phone_error = nil, nil, "The login was cancelled on AniList."
s:refresh(); shot("phone_05_failed")
s.mode = "manual"
s:refresh(); shot("phone_06_manual")
app:pop()
-- Kitsu: the phone shows the relay's login form, so step 2 differs.
local k = app:open("tracker_login", { tracker = Trackers.get("kitsu"), no_autostart = true })
k:refresh(); shot("phone_07_kitsu_idle")
k.session = s.session or { id = string.rep("x", 40), code = "K7Q4-M2PX", url = "https://example.org/api/komahon/login/K7Q4M2PX",
    page = "https://example.org/api/komahon/login", expires_in = 600, interval = 3, deadline = os.time() + 540 }
k.phase, k.opened = "waiting", false
k:refresh(); shot("phone_08_kitsu_waiting")
app:pop()
