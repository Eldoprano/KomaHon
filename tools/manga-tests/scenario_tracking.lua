local app = PLUGIN.app
local e = app:entry("mangadex", { id = "t1", title = "Frieren: Beyond Journey's End" })
e.chapters = { { id = "1", number = 1 } }
app:setFavorite(e, true)
app.settings:saveSetting("trackers", { anilist = { token = "x", expires = os.time() + 9999, username = "demo" } })
e.trackers = { anilist = { remote_id = 118586, title = "Sousou no Frieren", status = "reading", progress = 12, total_chapters = 140, score = 9 } }
app:showTab("library")
app:open("tracking", { entry = e }); shot("track_01_sheet")
app:open("options", { kind = "trackers" }); shot("track_02_services")
local Trackers = dofile(app.HERE .. "trackers/init.lua")
app:open("tracker_login", { tracker = Trackers.get("mal") }); shot("track_03_login_mal")
app:pop()
app:open("tracker_login", { tracker = Trackers.get("anilist") }); shot("track_04_login_anilist")
