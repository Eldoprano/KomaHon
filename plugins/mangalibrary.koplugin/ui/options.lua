-- Generic options/settings page used for Mihon's sheets and settings screens:
-- library filter/sort/display, chapter filter, settings, languages, source
-- filters, Suwayomi, repositories, trackers, backup & sync.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Options = Kit.Screen:extend{ name = "mangalibrary_options", swipe_back = true }

function Options:setup() self.page = 1 end

local KINDS = {}

-- Row helpers ----------------------------------------------------------------
local function header(text) return { header = text } end
local function toggle(app, key, title, subtitle, on_change)
    return { title = title, subtitle = subtitle, check = function() return app:pref(key) and true or false end,
        cb = function() app:setPref(key, not app:pref(key)); if on_change then on_change() end end }
end
local function radio(get, set, value, title, subtitle)
    return { title = title, subtitle = subtitle, radio = function() return get() == value end,
        cb = function() set(value) end }
end
local function action(title, subtitle, cb, icon)
    return { title = title, subtitle = subtitle, cb = cb, icon = icon }
end
local function filter_toggle(app, pref, key, title)
    return { title = title, check = function() return (app:pref(pref) or {})[key] and true or false end,
        cb = function()
            local f = app:pref(pref) or {}
            f[key] = not f[key] or nil
            app:setPref(pref, f)
        end }
end

KINDS.library_display = function(self, app)
    local get_sort = function() return app:pref("library_sort") end
    local set_sort = function(v)
        if app:pref("library_sort") == v then app:setPref("library_sort_desc", not app:pref("library_sort_desc"))
        else app:setPref("library_sort", v) end
    end
    local function sort_row(value, title)
        local r = radio(get_sort, set_sort, value, title)
        r.suffix = function() return get_sort() == value and (app:pref("library_sort_desc") and "↓" or "↑") or nil end
        return r
    end
    local cols = function() return app:pref("library_columns") end
    local set_cols = function(v) app:setPref("library_columns", v) end
    local display = function() return app:pref("library_display") end
    local set_display = function(v) app:setPref("library_display", v) end
    return "Library: filter, sort, display", {
        header("Filter"),
        filter_toggle(app, "library_filter", "downloaded", "Downloaded"),
        filter_toggle(app, "library_filter", "unread", "Unread"),
        filter_toggle(app, "library_filter", "started", "Started"),
        filter_toggle(app, "library_filter", "bookmarked", "Bookmarked"),
        filter_toggle(app, "library_filter", "completed", "Completed"),
        header("Sort (tap again to reverse)"),
        sort_row("alpha", "Alphabetically"),
        sort_row("last_read", "Last read"),
        sort_row("last_update", "Last update check"),
        sort_row("unread", "Unread count"),
        sort_row("total", "Total chapters"),
        sort_row("latest", "Latest chapter"),
        sort_row("added", "Date added"),
        header("Display"),
        radio(display, set_display, "grid", "Cover grid"),
        radio(display, set_display, "list", "List"),
        radio(cols, set_cols, 0, "Columns: automatic"),
        radio(cols, set_cols, 2, "Columns: 2"),
        radio(cols, set_cols, 3, "Columns: 3"),
        radio(cols, set_cols, 4, "Columns: 4"),
        toggle(app, "show_unread_badge", "Unread badge"),
        toggle(app, "show_continue_button", "Continue reading button"),
        toggle(app, "show_download_badge", "Downloaded badge"),
        toggle(app, "show_lang_badge", "Language badge"),
        toggle(app, "show_category_tabs", "Show category tabs"),
        toggle(app, "show_category_counts", "Show number of items in tabs"),
    }
end

KINDS.chapters = function(self, app)
    local get = function() return app:pref("chapter_sort_desc") end
    local set = function(v) app:setPref("chapter_sort_desc", v) end
    local rows = {
        header("Filter"),
        filter_toggle(app, "chapter_filter", "unread", "Unread"),
        filter_toggle(app, "chapter_filter", "downloaded", "Downloaded"),
        filter_toggle(app, "chapter_filter", "bookmarked", "Bookmarked"),
        header("Sort by chapter number"),
        radio(get, set, true, "Newest first"),
        radio(get, set, false, "Oldest first"),
    }
    -- Translation groups of this manga (Mihon's scanlator filter, per manga).
    local entry = self.entry
    if entry then
        local counts, names = {}, {}
        for _, c in ipairs(entry.chapters or {}) do
            local name = c.scanlator
            if name and name ~= "" then
                if not counts[name] then names[#names + 1] = name end
                counts[name] = (counts[name] or 0) + 1
            end
        end
        if #names >= 2 then
            table.sort(names, function(a, b) return counts[a] > counts[b] or (counts[a] == counts[b] and a < b) end)
            rows[#rows + 1] = header("Translation groups")
            for _, name in ipairs(names) do
                rows[#rows + 1] = { title = name, subtitle = counts[name] .. " chapter" .. (counts[name] == 1 and "" or "s"),
                    check = function()
                        local hidden = app:excludedScanlators(entry)
                        return not (hidden and hidden[name])
                    end,
                    cb = function()
                        local hidden = app:excludedScanlators(entry)
                        app:setScanlatorShown(entry, name, hidden and hidden[name] or false)
                    end }
            end
        end
    end
    return "Chapters: filter and sort", rows
end

KINDS.languages = function(self, app)
    local langs = {}
    local seen = {}
    local function add(l) if l and not seen[l] then seen[l] = true; langs[#langs + 1] = l end end
    for _, s in pairs(app.sources) do add(s.lang) end
    for _, e in ipairs(app.extensions:list()) do add(e.lang) end
    table.sort(langs)
    local LANG = dofile(HERE .. "browse.lua").LANG
    local rows = { header("Show sources and extensions in") }
    for _, l in ipairs(langs) do
        rows[#rows + 1] = { title = LANG[l] or l, subtitle = l, check = function() return (app:pref("browse_langs") or {})[l] and true or false end,
            cb = function()
                local t = app:pref("browse_langs") or {}
                t[l] = not t[l] or nil
                app:setPref("browse_langs", t)
            end }
    end
    return "Languages", rows
end

KINDS.source_filters = function(self, app)
    local source = self.source
    self.draft = self.draft or (function()
        local d = {}
        for k, v in pairs(self.filters or {}) do
            if type(v) == "table" then local c = {}; for i, x in ipairs(v) do c[i] = x end; d[k] = c else d[k] = v end
        end
        return d
    end)()
    local d = self.draft
    local rows = {}
    for _, f in ipairs(source.filters or {}) do
        rows[#rows + 1] = header(f.name or f.key)
        for i, opt in ipairs(f.options or {}) do
            local label, value = opt[1] or opt.label, opt[2] or opt.value
            if f.type == "multi" then
                rows[#rows + 1] = { title = label, check = function()
                    for _, v in ipairs(d[f.key] or {}) do if v == value then return true end end
                    return false
                end, cb = function()
                    d[f.key] = d[f.key] or {}
                    for j, v in ipairs(d[f.key]) do
                        if v == value then table.remove(d[f.key], j); return end
                    end
                    table.insert(d[f.key], value)
                end }
            else
                rows[#rows + 1] = { title = label, radio = function()
                    if d[f.key] == nil then return i == (f.default or 1) end
                    return d[f.key] == value
                end, cb = function() d[f.key] = value end }
            end
        end
    end
    self.footer = { { label = "Reset", cb = function() self.draft = {}; self:refresh() end },
        { label = "Apply", style = "filled", cb = function()
            local out = {}
            for k, v in pairs(self.draft) do
                if type(v) ~= "table" or #v > 0 then out[k] = v end
            end
            app:pop()
            if self.on_apply then self.on_apply(out) end
        end } }
    return "Filters · " .. source.name, rows
end

KINDS.settings = function(self, app)
    local mode = function() return app:pref("reader_mode") end
    local set_mode = function(v) app:setPref("reader_mode", v) end
    local next_policy = function() return app:pref("open_next_at_end") == "always" and "always" or "transition" end
    local set_next = function(v) app:setPref("open_next_at_end", v) end
    return "Settings", {
        header("General"),
        toggle(app, "start_in_manga", "Open Manga Library when KOReader starts"),
        toggle(app, "color_covers", "Colour covers",
            "For colour screens. Off: saved covers are grayscale and smaller. Applies to newly saved covers.",
            function() app:applyColorCovers() end),
        action("Download folder", app:downloadDir(), function()
            app:input("Download folder (absolute path)", app:downloadDir(), function(path)
                if path:sub(1, 1) ~= "/" or path == "/" or path:find("/%.%./") then
                    return app:message("Choose an absolute path to a dedicated manga folder.")
                end
                app.settings:saveSetting("download_dir", path); app:saveSettings(); self:refresh()
            end)
        end, "folder"),
        header("Library"),
        toggle(app, "update_on_open", "Update library automatically", "When opening the library, at most every 12 h"),
        toggle(app, "update_only_ongoing", "Skip completed series when updating"),
        toggle(app, "update_skip_unread", "Skip series with unread chapters"),
        toggle(app, "auto_download_new", "Download new chapters automatically"),
        action("New chapters to download per series", tostring(app:pref("auto_download_limit")), function()
            app:input("Limit", tostring(app:pref("auto_download_limit")), function(t)
                local n = tonumber(t); if n and n >= 1 then app:setPref("auto_download_limit", math.floor(n)) end
                self:refresh()
            end, { number = true })
        end),
        action("Edit categories", nil, function() app:open("categories") end, "label"),
        header("Reader"),
        radio(mode, set_mode, "ltr", "Default mode: left to right"),
        radio(mode, set_mode, "rtl", "Default mode: right to left (manga)"),
        radio(mode, set_mode, "vertical", "Default mode: vertical"),
        radio(mode, set_mode, "webtoon", "Default mode: webtoon"),
        toggle(app, "double_tap_zoom", "Double-tap to zoom"),
        { title = "Fit page width (instead of whole page)", check = function() return app:pref("reader_fit") == "width" end,
          cb = function() app:setPref("reader_fit", app:pref("reader_fit") == "width" and "page" or "width") end },
        radio(next_policy, set_next, "transition", "At chapter end: show next chapter page (tap to continue)"),
        radio(next_policy, set_next, "always", "At chapter end: open next chapter"),
        header("Downloads"),
        toggle(app, "delete_after_read", "Delete chapters after reading", "The open chapter is deleted when you leave it"),
        action("Download ahead while reading", (app:pref("download_ahead") or 0) == 0 and "Off" or (app:pref("download_ahead") .. " chapters"), function()
            app:menu("Download ahead", {
                { text = "Off", callback = function() app:setPref("download_ahead", 0); self:refresh() end },
                { text = "2 chapters", callback = function() app:setPref("download_ahead", 2); self:refresh() end },
                { text = "3 chapters", callback = function() app:setPref("download_ahead", 3); self:refresh() end },
                { text = "5 chapters", callback = function() app:setPref("download_ahead", 5); self:refresh() end },
                { text = "10 chapters", callback = function() app:setPref("download_ahead", 10); self:refresh() end },
            })
        end, "download"),
        action("Download queue", nil, function() app:open("downloads") end, "download"),
        header("Tracking"),
        action("Tracking services", "AniList, MyAnimeList, Kitsu, MangaUpdates", function()
            app:open("options", { kind = "trackers" }) end, "tracking"),
        toggle(app, "tracker_auto_update", "Update trackers after reading"),
        header("Browse"),
        action("Extension repositories", nil, function() app:open("options", { kind = "repos" }) end, "extension"),
        action("Suwayomi server", (app.settings:readSetting("suwayomi") or {}).url or "Not connected",
            function() app:open("options", { kind = "suwayomi" }) end, "sync"),
        toggle(app, "show_nsfw", "Show 18+ sources"),
        header("Data and storage"),
        action("Backup, restore and sync", "Mihon .tachibk, SyncYomi", function()
            app:open("options", { kind = "data" }) end, "storage"),
        action("Clear cover cache", nil, function()
            app:confirm("Delete cached cover images? Library covers download again when shown.", "Clear", function()
                local lfs = require("libs/libkoreader-lfs")
                local dir = app.covers.dir
                local n = 0
                for f in lfs.dir(dir) do
                    if f:match("^[0-9a-f]+%.%a+$") then os.remove(dir .. "/" .. f); n = n + 1 end
                end
                app:toast(n .. " file(s) removed")
            end)
        end, "delete"),
        header("KOReader"),
        action("KOReader settings and file browser", nil, function()
            app:closeAll()
        end, "folder"),
        action("Send logs", not app:hasLogServer() and "No log server in this build"
            or app:lastLogCode() and ("Last code: " .. app:lastLogCode())
            or "Crash log and device info for a bug report", function() app:sendLogs() end, "error"),
        action("About", "Manga Library " .. app.VERSION, function()
            app:message("Manga Library " .. app.VERSION .. "\nA Mihon-style manga app for KOReader.\n\n" ..
                "Sources: " .. #app:sourceList() .. " installed\nLibrary: " .. #app:favorites() .. " manga")
        end, "info"),
    }
end

KINDS.repos = function(self, app)
    local ext = app.extensions
    local rows = { header("Extension servers") }
    local function server_sub(r)
        local st = r.status or {}
        local parts = { r.enabled and "Active" or "Disabled" }
        if st.error then parts[#parts + 1] = "error: " .. tostring(st.error):sub(1, 60)
        elseif st.count then parts[#parts + 1] = st.count .. " extensions" end
        if st.checked then
            local age = math.max(0, os.time() - st.checked)
            parts[#parts + 1] = "checked " .. (age < 3600 and (math.floor(age / 60) .. " min") or (math.floor(age / 3600) .. " h")) .. " ago"
        end
        return table.concat(parts, " · ")
    end
    local servers = ext:repos()
    for _, r in ipairs(servers) do
        rows[#rows + 1] = action(r.url, server_sub(r), function()
            app:menu(r.url, {
                { text = "Use only this server", enabled = #servers > 1, callback = function()
                    ext:useOnlyRepo(r.url); self:refresh() end },
                { text = r.enabled and "Disable" or "Enable", callback = function()
                    ext:setRepoEnabled(r.url, not r.enabled); self:refresh() end },
                { text = "Edit address", callback = function()
                    app:input("Extension server", r.url, function(url)
                        local added, err = ext:addRepo(url)
                        if not added then return app:message(err) end
                        if added ~= r.url then ext:removeRepo(r.url) end
                        self:refresh()
                    end)
                end },
                { text = "Remove", callback = function()
                    app:confirm("Remove extension server?\n" .. r.url .. "\nInstalled extensions stay installed.", "Remove", function()
                        ext:removeRepo(r.url); self:refresh()
                    end)
                end },
            })
        end, r.enabled and "public" or "extension")
    end
    rows[#rows + 1] = action("Add server", "Address of a server (index.json is added if missing)", function()
        app:input("Extension server address", "https://", function(url)
            local added, err = ext:addRepo(url)
            if not added then return app:message(err) end
            self:refresh()
        end, { hint = "https://you.github.io/your-repo/" })
    end, "add")
    if #servers > 0 then
        rows[#rows + 1] = action("Check for updates now", nil, function()
            app:online(function()
                ext:checkUpdates(function(err, count, errors)
                    if err then app:message("Check failed: " .. tostring(err))
                    elseif errors and #errors > 0 then app:message(table.concat(errors, "\n"))
                    else app:toast((count or 0) .. " update(s) available") end
                    if not self.closed then self:refresh() end
                end, { force = true })
            end)
        end, "refresh")
    end
    rows[#rows + 1] = header("About")
    rows[#rows + 1] = { title = "Host your own server", subtitle = "Any static web host or GitHub Pages; see EXTENSION-SERVER.md" }
    rows[#rows + 1] = { title = "Checked every 12 h when Browse opens", subtitle = "Only when Wi-Fi is already on" }
    rows[#rows + 1] = { title = "Mihon APK repos cannot run here.", subtitle = "For those, connect a Suwayomi server." }
    return "Extension servers", rows
end

KINDS.suwayomi = function(self, app)
    local cfg = app.settings:readSetting("suwayomi") or {}
    local function save(field, value)
        cfg[field] = value ~= "" and value or nil
        app.settings:saveSetting("suwayomi", next(cfg) and cfg or nil)
        app:saveSettings()
        self:refresh()
    end
    local cached = app.settings:readSetting("suwayomi_sources") or {}
    return "Suwayomi server", {
        header("Server"),
        action("Server URL", cfg.url or "e.g. http://192.168.1.10:4567", function()
            app:input("Suwayomi URL", cfg.url or "http://", function(t) save("url", t:gsub("/+$", "")) end)
        end, "public"),
        action("Username (Basic auth)", cfg.username or "none", function()
            app:input("Username", cfg.username or "", function(t) save("username", t) end)
        end),
        action("Password", cfg.password and "••••••" or "none", function()
            app:input("Password", "", function(t) save("password", t) end, { password = true })
        end),
        action("Login type", ({ basic = "Basic auth", ui_login = "Web UI login (JWT)", none = "No login" })[cfg.auth_mode or (cfg.username and "basic" or "none")],
            function()
                app:menu("Suwayomi login type", {
                    { text = "Basic auth (server.conf authMode = basic_auth)", callback = function() save("auth_mode", "basic") end },
                    { text = "Web UI login (authMode = ui_login)", callback = function() save("auth_mode", "ui_login") end },
                    { text = "No login", callback = function() save("auth_mode", "none") end },
                })
            end),
        header("Status"),
        action("Test connection and load sources", #cached .. " source(s) cached", function()
            if not cfg.url then return app:message("Set the server URL first.") end
            self.status = "Connecting…"; self:refresh()
            app:job(function(http)
                local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
                local client = Suwayomi.new(http, cfg)
                local about = client:about()
                return { about = about, sources = client:sources(), ext = client:extensions() }
            end, function(r)
                self.status = nil
                app.settings:saveSetting("suwayomi_sources", r.sources)
                app.extensions:storeSuwayomiExtensions(r.ext)
                app:saveSettings()
                app:loadSources()
                local version = type(r.about) == "table" and (r.about.version or r.about.name) or tostring(r.about)
                app:message("Connected to Suwayomi " .. tostring(version) .. "\n" .. #(r.sources or {}) .. " sources, " ..
                    #(r.ext or {}) .. " extensions.\nInstall more in Browse → Extensions.")
                if not self.closed then self:refresh() end
            end, function(err)
                self.status = nil
                app:message("Connection failed:\n" .. tostring(err))
                if not self.closed then self:refresh() end
            end, { timeout = 60 })
        end, "sync"),
        action("Disconnect", nil, function()
            app.settings:delSetting("suwayomi"); app.settings:delSetting("suwayomi_sources")
            app.settings:delSetting("suwayomi_extensions"); app:saveSettings(); app:loadSources(); self:refresh()
        end, "close"),
        header("Help"),
        { title = "Suwayomi runs real Mihon extensions", subtitle = "Self-host it (Docker) on a PC/NAS/VPS; see SUWAYOMI.md" },
    }
end

KINDS.trackers = function(self, app)
    local ok, Trackers = pcall(dofile, app.HERE .. "trackers/init.lua")
    local rows = { header("Services") }
    if not ok or type(Trackers) ~= "table" then
        rows[#rows + 1] = { title = "Trackers unavailable", subtitle = tostring(Trackers) }
        return "Tracking", rows
    end
    local creds = app.settings:readSetting("trackers") or {}
    for _, t in ipairs(Trackers.list()) do
        local logged = creds[t.id] ~= nil
        rows[#rows + 1] = action(t.name, logged and "Logged in · tap to log out" or "Tap to log in", function()
            if logged then
                app:confirm("Log out of " .. t.name .. "?", "Log out", function()
                    creds[t.id] = nil
                    app.settings:saveSetting("trackers", creds); app:saveSettings(); self:refresh()
                end)
            else
                app:open("tracker_login", { tracker = t, on_done = function() self:refresh() end })
            end
        end, logged and "check" or "tracking")
    end
    return "Tracking", rows
end

KINDS.data = function(self, app)
    local sync_cfg = app.settings:readSetting("syncyomi") or {}
    local last = app.settings:readSetting("last_sync")
    return "Data and storage", {
        header("Backup (Mihon compatible .tachibk)"),
        action("Create backup", app:downloadDir() .. "/backups", function() app:open("backup", { mode = "create" }) end, "storage"),
        action("Restore backup", "Pick a .tachibk file (e.g. from Mihon)", function() app:open("backup", { mode = "restore" }) end, "history"),
        header("Move settings to this device"),
        action("Import settings from a link…", "Settings file or Mihon backup on your own site; shows changes first", function()
            app:input("Link to the settings file", app.settings:readSetting("config_import_url") or "https://", function(t)
                t = t:match("^%s*(.-)%s*$")
                if not t:match("^[Hh][Tt][Tt][Pp][Ss]?://[^%s]+$") then return app:message("Enter an http(s) link.") end
                app.settings:saveSetting("config_import_url", t); app:saveSettings()
                app:open("backup", { mode = "import", url = t })
            end, { description = "A raw link to mangalibrary-config.json, a Mihon .tachibk, or a text file holding such a link." })
        end, "download"),
        action("Import from a file on this device", "mangalibrary-config.json or a Mihon backup", function()
            app:open("backup", { mode = "import_file" })
        end, "folder"),
        action("Export settings", "Writes mangalibrary-config.json (contains secrets)", function()
            app:confirm("The exported file contains your SyncYomi API key, tracker logins and server passwords. " ..
                "Anyone who gets it can use them. Keep it private and delete it after moving it.",
                "Export", function() app:open("backup", { mode = "export_config" }) end)
        end, "storage"),
        header("Sync (SyncYomi server)"),
        action("Server URL", sync_cfg.url or "Not set", function()
            app:input("SyncYomi URL", sync_cfg.url or "https://", function(t)
                sync_cfg.url = t:gsub("/+$", ""); app.settings:saveSetting("syncyomi", sync_cfg); app:saveSettings(); self:refresh()
            end)
        end, "public"),
        action("API key", sync_cfg.api_key and "••••••" or "Not set", function()
            app:input("SyncYomi API key", "", function(t)
                sync_cfg.api_key = t ~= "" and t or nil; app.settings:saveSetting("syncyomi", sync_cfg); app:saveSettings(); self:refresh()
            end, { password = true })
        end),
        action("Sync now", last and ("Last: " .. os.date("%Y-%m-%d %H:%M", last)) or "Never", function()
            app:open("backup", { mode = "sync" })
        end, "sync"),
    }
end

-- Rendering ------------------------------------------------------------------
function Options:build()
    local app, m = self.app, self.m
    local builder = KINDS[self.kind] or KINDS.settings
    local title, rows = builder(self, app)
    self.rows = rows
    local y = self:topBar{ title = title, subtitle = self.status, back = function() app:pop() end }
    local footer_h = self.footer and S(60) or 0
    local pager_h = S(36)
    local bottom = m.h - footer_h - pager_h
    local row_h, head_h, sub_h = S(50), S(34), S(62)
    local pages, cur, used = {}, {}, 0
    for _, row in ipairs(rows) do
        local rh = row.header and head_h or (row.subtitle and sub_h or row_h)
        if used + rh > bottom - y and #cur > 0 then pages[#pages + 1] = cur; cur, used = {}, 0 end
        cur[#cur + 1] = { row = row, h = rh }; used = used + rh
    end
    if #cur > 0 then pages[#pages + 1] = cur end
    self.total_pages = math.max(1, #pages)
    self.page = math.max(1, math.min(self.page, self.total_pages))
    local ry = y
    for _, item in ipairs(pages[self.page] or {}) do
        local row, rh = item.row, item.h
        if row.header then
            self:text(row.header, m.pad, ry + S(10), m.w - 2 * m.pad, { size = 13, bold = true, color = Kit.DARK })
        else
            local x = m.pad
            if row.icon then
                self:icon(row.icon, x, ry + math.floor((rh - S(24)) / 2), S(24)); x = x + S(24) + m.pad
            end
            local right_w = 0
            if row.check or row.radio then
                local on = (row.check or row.radio)()
                local icon = row.check and (on and "checkbox" or "checkbox_blank") or (on and "radio_on" or "radio_off")
                self:icon(icon, m.w - m.pad - S(26), ry + math.floor((rh - S(26)) / 2), S(26))
                right_w = S(36)
                local suffix = row.suffix and row.suffix()
                if suffix then
                    self:text(suffix, m.w - m.pad - S(26) - S(30), ry, S(24), { size = 18, bold = true, h = rh })
                    right_w = right_w + S(30)
                end
            end
            local tw = m.w - x - m.pad - right_w
            if row.subtitle then
                self:text(row.title, x, ry + S(9), tw, { size = 15 })
                self:text(row.subtitle, x, ry + S(35), tw, { size = 12, color = Kit.DARK })
            else
                self:text(row.title, x, ry, tw, { size = 15, h = rh })
            end
            self:rect(x, ry + rh - 1, m.w - x - m.pad, 1, Kit.LIGHT)
            if row.cb then
                self:hit(0, ry, m.w, rh, function()
                    row.cb()
                    if self.on_change then self.on_change() end
                    if not self.closed and app:top() == self then self:refresh() end
                end)
            end
        end
        ry = ry + rh
    end
    self:pager(self.page, self.total_pages, bottom, function(p) self:goPage(p) end)
    if self.footer then
        local n = #self.footer
        local bw = math.floor((m.w - m.pad * (n + 1)) / n)
        for i, b in ipairs(self.footer) do
            self:button(b.label, m.pad + (i - 1) * (bw + m.pad), m.h - footer_h + S(9), bw, footer_h - S(18), b.cb, b.style)
        end
    end
end

function Options:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
end

Options.KINDS = KINDS
return Options
