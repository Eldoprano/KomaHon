-- Build settings for your own KomaHon build. Nothing here is a secret, but
-- it names your servers, so keep your values out of git:
--
--   cp buildconfig.lua buildconfig.local.lua    # then edit the copy
--
-- buildconfig.local.lua is ignored by git; its values win over these.
-- tools/package_manga.py packages it, and copy it next to the plugin when
-- you install from `git archive` (see AGENTS.md).
return {
    -- "Send logs" uploads here: the log endpoint of a komahon-backend server,
    -- e.g. "https://example.org/api/hub/public/logs". HTTPS only. Left empty,
    -- Settings -> Send logs says this build has no log server.
    log_url = nil,
    -- "Log in with your phone" for the trackers (a QR code, no client ID to
    -- set up, no password on the e-ink keyboard): the login relay of a
    -- komahon-backend server, e.g.
    -- "https://example.org/api/komahon/login". Left empty, only the manual
    -- login (own client ID, paste the code) is offered.
    login_url = nil,
    -- "Upload from your phone" in Restore backup: the backup drop of a
    -- komahon-backend server. Left empty it is taken from login_url
    -- (".../api/komahon/login" -> ".../api/komahon/backup"); with neither,
    -- the button is not shown.
    backup_url = nil,
}
