-- Build settings of KomaHon: the servers it uses out of the box.
--
-- To build with your own servers, copy this file and edit the copy:
--
--   cp buildconfig.lua buildconfig.local.lua
--
-- buildconfig.local.lua is ignored by git; its values win over these.
-- tools/package_manga.py packages it, and copy it next to the plugin when
-- you install from `git archive` (see AGENTS.md).
return {
    -- The Suwayomi server used until the reader sets their own (Settings ->
    -- Suwayomi server): the KomaHon server, shared by everybody and without
    -- a login. It runs the Mihon extensions; a gate in front of it refuses
    -- what would change it for everybody (repos, settings, uninstalling).
    -- Set to false for a build without a default server.
    suwayomi_url = "https://suwayomi.eldo.makes.moe",
    -- "Send logs" uploads here: the log endpoint of a komahon-backend server.
    -- HTTPS only. Set to false, Settings -> Send logs says this build has no
    -- log server.
    log_url = "https://koma-hon.makes.moe/api/hub/public/logs",
    -- "Log in with your phone" for the trackers (a QR code, no client ID to
    -- set up, no password on the e-ink keyboard): the login relay of a
    -- komahon-backend server. Set to false, only the manual login (own
    -- client ID, paste the code) is offered.
    login_url = "https://koma-hon.makes.moe/api/komahon/login",
    -- "Upload from your phone" in Restore backup: the backup drop of a
    -- komahon-backend server. Left empty it is taken from login_url
    -- (".../api/komahon/login" -> ".../api/komahon/backup"); with neither,
    -- the button is not shown.
    backup_url = nil,
}
