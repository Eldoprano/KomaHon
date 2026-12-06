-- Generic options/settings page used for Mihon's sheets and settings screens:
-- library filter/sort/display, chapter filter, settings, languages, source
-- filters, Suwayomi, repositories, trackers, backup & sync.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local Storage = dofile(HERE .. "../storage.lua")
local S = Kit.S
local Power = dofile(HERE .. "../poweroff.lua")

local Options = Kit.Screen:extend{ name = "mangalibrary_options", swipe_back = true }

function Options:setup() self.page = 1 end

local KINDS = {}

-- Row helpers ----------------------------------------------------------------
local UIManager = require("ui/uimanager")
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
-- One row for a group of mutually exclusive options: the subtitle shows the
-- current value, tapping opens a picker page (KINDS.choice) with one radio row
-- per option. spec = { title, get, set, options = { { value, label, sub,
-- suffix } }, stay = keep the picker open after a pick, text = function giving
-- the subtitle (default: label of the current value) }.
local function choice(self, app, spec)
    local current = spec.text and spec.text() or (function()
        local v = spec.get()
        for _, o in ipairs(spec.options) do if o.value == v then return o.label end end
        return tostring(v)
    end)()
    return { title = spec.title, subtitle = current, more = true, cb = function()
        app:open("options", { kind = "choice", spec = spec, on_change = self.on_change })
    end }
end
-- A row that opens another settings page.
-- "KOReader in the Kobo menu": a row only where NickelMenu is installed.
local function nickel_row()
    local Nm = dofile(HERE .. "../nickelmenu.lua")
    if not Nm.available() then return nil end
    return { title = "KOReader in the Kobo menu",
        subtitle = "Adds KOReader next to KomaHon in the home screen menu. Shows after a Kobo restart.",
        check = function() return Nm.enabled() end,
        cb = function()
            local want = not Nm.enabled()
            local ok, err = Nm.set(want)
            if not ok then require("ui/uimanager"):show(require("ui/widget/infomessage"):new{
                text = "Could not change the Kobo menu:\n" .. tostring(err) }) end
        end }
end
local function page(app, title, subtitle, kind, icon)
    return { title = title, subtitle = subtitle, more = true, icon = icon,
        cb = function() app:open("options", { kind = kind }) end }
end

-- Mihon's three-state filter: tap once = only those (✓), twice = all but
-- those (✗), three times = off. Stored as true / false / nil.
local function filter_toggle(app, pref, key, title)
    return { title = title, check = function()
            local v = (app:pref(pref) or {})[key]
            if v == false then return "excluded" end
            return v and true or false
        end,
        cb = function()
            local f = app:pref(pref) or {}
            if f[key] == true then f[key] = false
            elseif f[key] == false then f[key] = nil
            else f[key] = true end
            app:setPref(pref, f)
        end }
end

KINDS.choice = function(self, app)
    local spec = self.spec
    local rows = {}
    for _, o in ipairs(spec.options) do
        local r = radio(spec.get, function(v)
            spec.set(v)
            if not spec.stay then app:pop() end
        end, o.value, o.label, o.sub)
        r.suffix = o.suffix
        rows[#rows + 1] = r
    end
    return spec.title, rows
end

KINDS.library_display = function(self, app)
    local get_sort = function() return app:pref("library_sort") end
    local set_sort = function(v)
        if app:pref("library_sort") == v then app:setPref("library_sort_desc", not app:pref("library_sort_desc"))
        else
            -- A new sort starts in its natural direction: the biggest, newest
            -- or most recently read first; only the alphabet runs upwards.
            app.prefs.library_sort_desc = (v ~= "alpha")
            app:setPref("library_sort", v)
        end
    end
    local SORTS = { { "alpha", "Alphabetically" }, { "last_read", "Last read" }, { "last_update", "Last update check" },
        { "unread", "Unread count" }, { "total", "Total chapters" }, { "latest", "Latest chapter" }, { "added", "Date added" } }
    local sort_opts = {}
    for _, d in ipairs(SORTS) do
        sort_opts[#sort_opts + 1] = { value = d[1], label = d[2], suffix = function()
            return get_sort() == d[1] and (app:pref("library_sort_desc") and "↓" or "↑") or nil end }
    end
    local function sort_text()
        for _, d in ipairs(SORTS) do
            if d[1] == get_sort() then return d[2] .. (app:pref("library_sort_desc") and " ↓" or " ↑") end
        end
        return tostring(get_sort())
    end
    local badges = { "show_chapter_badge", "show_unread_badge", "show_continue_button", "show_download_badge", "show_lang_badge" }
    local n_badges = 0
    for _, k in ipairs(badges) do if app:pref(k) then n_badges = n_badges + 1 end end
    return "Library: filter, sort, display", {
        header("Filter"),
        filter_toggle(app, "library_filter", "downloaded", "Downloaded"),
        filter_toggle(app, "library_filter", "unread", "Unread"),
        filter_toggle(app, "library_filter", "started", "Started"),
        filter_toggle(app, "library_filter", "bookmarked", "Bookmarked"),
        filter_toggle(app, "library_filter", "completed", "Completed"),
        header("Sort and display"),
        choice(self, app, { title = "Sort by (tap again to reverse)", get = get_sort, set = set_sort, options = sort_opts,
            stay = true, text = sort_text }),
        choice(self, app, { title = "Display", get = function() return app:pref("library_display") end,
            set = function(v) app:setPref("library_display", v) end,
            options = { { value = "grid", label = "Cover grid" }, { value = "list", label = "List" } } }),
        choice(self, app, { title = "Columns", get = function() return app:pref("library_columns") end,
            set = function(v) app:setPref("library_columns", v) end,
            options = { { value = 0, label = "Automatic" }, { value = 2, label = "2" }, { value = 3, label = "3" },
                { value = 4, label = "4" } } }),
        page(app, "Badges and buttons", n_badges .. " of " .. #badges .. " shown", "library_badges"),
        toggle(app, "show_category_tabs", "Show category tabs"),
        toggle(app, "show_category_counts", "Show number of items in tabs"),
    }
end

KINDS.library_badges = function(self, app)
    return "Badges and buttons", {
        toggle(app, "show_chapter_badge", "Current chapter number", "The chapter you are on"),
        toggle(app, "show_unread_badge", "Unread count"),
        toggle(app, "show_continue_button", "Continue reading button"),
        toggle(app, "show_download_badge", "Downloaded count"),
        toggle(app, "show_lang_badge", "Language badge"),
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
        header("Sort"),
        choice(self, app, { title = "Sort by chapter number", get = get, set = set,
            options = { { value = true, label = "Newest first" }, { value = false, label = "Oldest first" } } }),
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
            elseif #(f.options or {}) < 3 then
                rows[#rows + 1] = { title = label, radio = function()
                    if d[f.key] == nil then return i == (f.default or 1) end
                    return d[f.key] == value
                end, cb = function() d[f.key] = value end }
            end
        end
        if f.type ~= "multi" and #(f.options or {}) >= 3 then
            rows[#rows] = nil -- the header becomes the picker's title
            local opts = {}
            for i, opt in ipairs(f.options) do
                opts[i] = { value = opt[2] or opt.value, label = opt[1] or opt.label }
            end
            rows[#rows + 1] = choice(self, app, { title = f.name or f.key, options = opts,
                get = function()
                    if d[f.key] == nil then
                        local o = f.options[f.default or 1]
                        return o and (o[2] or o.value)
                    end
                    return d[f.key]
                end, set = function(v) d[f.key] = v end })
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
    local rows = {
        header("General"),
        toggle(app, "start_in_manga", "Open KomaHon when KOReader starts"),
        toggle(app, "color_covers", "Colour covers",
            "For colour screens. Off: saved covers are grayscale and smaller. Applies to newly saved covers.",
            function() app:applyColorCovers() end),
        header("Library"),
        page(app, "Library updates", (app:pref("update_on_open") and "Daily" or "Manual") ..
            " · " .. app:keptUpdatedCount() .. " kept updated" ..
            (app:pref("auto_download_new") and " · downloads new chapters" or ""), "library_updates", "refresh"),
        action("Edit categories", nil, function() app:open("categories") end, "label"),
        header("Reader"),
        choice(self, app, { title = "Default reading mode", get = mode, set = set_mode, options = {
            { value = "ltr", label = "Left to right" }, { value = "rtl", label = "Right to left (manga)" },
            { value = "vertical", label = "Vertical" }, { value = "webtoon", label = "Webtoon" } } }),
        -- For manga without their own choice (reader menu: Fit, Rotate).
        choice(self, app, { title = "Default fit and rotation",
            get = function() return app:pref("reader_fit") .. (app:pref("reader_rotate") and "_rotated" or "") end,
            set = function(v)
                app:setPref("reader_fit", v:match("^width") and "width" or "page")
                app:setPref("reader_rotate", v:find("_rotated", 1, true) ~= nil)
            end, options = {
                { value = "page", label = "Fit page" },
                { value = "width", label = "Fit width" },
                { value = "page_rotated", label = "Fit page, rotated", sub = "Landscape" },
                { value = "width_rotated", label = "Fit width, rotated", sub = "Landscape, the page scrolls down" } } }),
        choice(self, app, { title = "At chapter end", get = next_policy, set = set_next, options = {
            { value = "transition", label = "Show next chapter page", sub = "Tap to continue" },
            { value = "always", label = "Open next chapter" } } }),
        toggle(app, "double_tap_zoom", "Double-tap to zoom"),
        toggle(app, "crop_borders", "Crop white borders", "Fits the page content to the screen; starts with the next chapter you open"),
        choice(self, app, { title = "Border noise tolerance", get = function() return app:pref("crop_noise") end,
            set = function(v) app:setPref("crop_noise", v) end, options = {
                { value = 0, label = "None", sub = "Any mark stops the crop" },
                { value = 0.01, label = "1%" },
                { value = 0.02, label = "2%", sub = "Default" },
                { value = 0.05, label = "5%", sub = "Ignores specks and edge lines" },
                { value = 0.10, label = "10%", sub = "Crops harder" } } }),
        choice(self, app, { title = "Sleep screen", get = function() return app:pref("sleep_screen") end,
            set = function(v) app:setPref("sleep_screen", v) end, options = {
                { value = "page", label = "Current page", sub = "Reader page, manga cover, or logo; 18+ manga get the logo" },
                { value = "page_always", label = "Always the current page", sub = "Same, also for manga marked 18+" },
                { value = "logo", label = "Logo" },
                { value = "name", label = "Name only" },
                { value = "text", label = "Text only", sub = "A white screen with the sleep message" } } }),
        choice(self, app, { title = "Power off after sleep", get = function() return Power.get() end,
            set = function(v) Power.set(v) end, options = {
                { value = 15 * 60, label = "15 minutes" }, { value = 30 * 60, label = "30 minutes" },
                { value = 45 * 60, label = "45 minutes", sub = "Default" }, { value = 60 * 60, label = "1 hour" },
                { value = 2 * 3600, label = "2 hours" }, { value = 24 * 3600, label = "1 day" },
                { value = 3 * 24 * 3600, label = "3 days", sub = "KOReader's default" } } }),
        header("Downloads"),
        page(app, "Downloads and storage", app:downloadDir() .. " · " .. Storage.freeText(Storage.space(app:downloadDir())),
            "storage", "download"),
        action("Download queue", nil, function() app:open("downloads") end, "download"),
        header("Sources and tracking"),
        action("Tracking services", app:pref("tracker_auto_update") and "AniList, MyAnimeList, Kitsu, MangaUpdates · updates after reading"
            or "AniList, MyAnimeList, Kitsu, MangaUpdates", function()
            app:open("options", { kind = "trackers" }) end, "tracking"),
        action("Extension repos", "Mihon repos of the Suwayomi server", function()
            app:open("options", { kind = "repos" }) end, "extension"),
        action("Suwayomi server", app:suwayomiLabel(),
            function() app:open("options", { kind = "suwayomi" }) end, "sync"),
        toggle(app, "show_nsfw", "Show 18+ sources"),
        header("Data and help"),
        action("Backup, restore and sync", "Mihon .tachibk, SyncYomi", function()
            app:open("options", { kind = "data" }) end, "storage"),
        action("KOReader settings and file browser", nil, function()
            app:closeAll()
        end, "folder"),
        action("Send logs", not app:hasLogServer() and "No log server in this build"
            or app:lastLogCode() and ("Last code: " .. app:lastLogCode())
            or "Crash log and device info for a bug report", function() app:sendLogs() end, "error"),
        action("About", "KomaHon " .. app.VERSION, function()
            dofile(HERE .. "about.lua").show(app)
        end, "info"),
    }
    local nm = nickel_row()
    if nm then table.insert(rows, #rows - 1, nm) end
    return "Settings", rows
end

-- The sources of the manga kept updated, for "Sources": { id, source, count }.
local function update_sources(app)
    local counts = {}
    for _, entry in pairs(app.library) do
        if entry.favorite and entry.keep_updated and app.sources[entry.source] then
            counts[entry.source] = (counts[entry.source] or 0) + 1
        end
    end
    local list = {}
    for id, n in pairs(counts) do list[#list + 1] = { id = id, source = app.sources[id], count = n } end
    table.sort(list, function(a, b) return (a.source.name or ""):lower() < (b.source.name or ""):lower() end)
    return list
end

KINDS.library_updates = function(self, app)
    return "Library updates", {
        toggle(app, "update_on_open", "Update automatically", "When the app opens on Wi-Fi, once a day"),
        action("Update now", app:keptUpdatedCount() .. " manga kept updated", function()
            app:pop(); app:updateLibrary() end, "refresh"),
        header("Keep updated is set on each manga page"),
        toggle(app, "update_only_ongoing", "Skip completed series"),
        toggle(app, "update_skip_unread", "Skip series with unread chapters"),
        page(app, "Sources", (function()
            local list = update_sources(app)
            local off = 0
            for _, item in ipairs(list) do if app:skipsSourceInUpdates(item.id) then off = off + 1 end end
            return #list == 0 and "No manga kept updated" or (off == 0 and "All updated" or (off .. " of " .. #list .. " left out"))
        end)(), "update_sources"),
        toggle(app, "auto_download_new", "Download new chapters automatically"),
        action("New chapters to download per series", tostring(app:pref("auto_download_limit")), function()
            app:input("Limit", tostring(app:pref("auto_download_limit")), function(t)
                local n = tonumber(t); if n and n >= 1 then app:setPref("auto_download_limit", math.floor(n)) end
                self:refresh()
            end, { number = true })
        end),
    }
end

KINDS.update_sources = function(self, app)
    local rows = { header("Update manga kept updated from") }
    for _, item in ipairs(update_sources(app)) do
        local id = item.id
        rows[#rows + 1] = { title = item.source.name or id,
            subtitle = item.count .. " kept updated",
            check = function() return not app:skipsSourceInUpdates(id) end,
            cb = function() app:setSkipSourceInUpdates(id, not app:skipsSourceInUpdates(id)) end }
    end
    if #rows == 1 then rows[1] = header("No manga kept updated") end
    return "Sources", rows
end

-- Where extensions come from: the Mihon repos of the Suwayomi server (Mihon
-- extensions run there) and KomaHon's own extension servers (Lua sources),
-- plus the 18+ switch.
local function repo_label(r)
    if r.name then return r.name end
    local host, path = tostring(r.url):match("^https?://([^/]+)(.*)$")
    if host == "raw.githubusercontent.com" then
        local owner, repo = path:match("^/([^/]+)/([^/]+)")
        if owner then return owner .. "/" .. repo end
    end
    return host or tostring(r.url)
end
local SHARED_NOTE = "The KomaHon server picks its extension repositories"
KINDS.repos = function(self, app)
    local ext = app.extensions
    local cfg, shared = app:suwayomiConfig()
    local where = shared and "the KomaHon server" or "your Suwayomi server"
    local rows = {
        toggle(app, "show_nsfw", "Show 18+ sources", "Sources and extensions marked 18+ (also in Settings)",
            function() ext:invalidate() end),
        header("Mihon extension repos (on " .. where .. ")"),
    }
    if not (cfg and cfg.url) then
        rows[#rows + 1] = action("Connect a Suwayomi server", "Mihon extensions run on it; KomaHon reads them",
            function() app:open("options", { kind = "suwayomi" }) end, "sync")
    else
        -- Read the list from the server once per visit, only when Wi-Fi is
        -- already on (tap "Reload" to bring it up).
        local function load(force)
            self.mihon_state = "loading"
            local function go()
                ext:refreshSuwayomiRepos(function(err)
                    self.mihon_state = err and "error" or "done"
                    self.mihon_error = err and tostring(err) or nil
                    if not self.closed then self:refresh() end
                end)
            end
            if force then app:online(go) else go() end
        end
        if self.mihon_state == nil and app:isOnline() then
            -- Not inside build(): the job's callback refreshes this screen.
            self.mihon_state = "loading"
            require("ui/uimanager"):nextTick(function() if not self.closed then load(false) end end)
        end
        local list, known = ext:suwayomiRepos()
        for _, r in ipairs(list) do
            rows[#rows + 1] = action(repo_label(r), r.url, function()
                app:message(repo_label(r) .. "\n" .. tostring(r.url) .. "\n\n" ..
                    (shared and (SHARED_NOTE .. ".") or "To remove it, use the Suwayomi web interface."))
            end, "extension")
        end
        if #list == 0 then
            rows[#rows + 1] = { title = known and "No Mihon repos on the server yet" or "Not loaded yet",
                subtitle = not shared and "Add one below (Keiyoushi and others publish an index URL)" or nil }
        end
        local state = self.mihon_state
        rows[#rows + 1] = action(state == "loading" and ("Loading from " .. where .. "…") or "Reload from server",
            state == "error" and ("Could not load: " .. tostring(self.mihon_error):sub(1, 70))
                or (not known and "Shown: repos of the extensions seen so far") or nil,
            function() if self.mihon_state ~= "loading" then load(true) end end, "refresh")
        if shared then
            -- The same server for everybody: its repos are not edited here.
            rows[#rows + 1] = { title = SHARED_NOTE, icon = "info",
                subtitle = "With your own Suwayomi server you choose them yourself",
                cb = function() app:open("options", { kind = "suwayomi" }) end }
        else
            rows[#rows + 1] = action("Add Mihon repo", "Index URL, e.g. https://example.org/index.min.json", function()
                app:input("Mihon extension repo (index URL)", "https://", function(url)
                    self.mihon_state = "loading"; self:refresh()
                    app:online(function()
                        ext:addSuwayomiRepo(url, function(err, r)
                            self.mihon_state = "done"
                            if err then app:message("Could not add the repo:\n" .. tostring(err))
                            elseif r and r.failed and #r.failed > 0 then
                                app:message("The Suwayomi server refused the repo:\n" .. tostring(r.failed[1].error))
                            elseif r and r.added and #r.added > 0 then
                                app:toast("Repo added. Its extensions are in Browse → Extensions.")
                            else app:toast("Your Suwayomi server already has this repo") end
                            if not self.closed then self:refresh() end
                        end)
                    end)
                end, { hint = "https://example.org/repo/index.min.json" })
            end, "add")
        end
    end
    rows[#rows + 1] = header("About")
    rows[#rows + 1] = { title = "Mihon repos list APK extensions", subtitle = "The Suwayomi server runs them and keeps them up to date" }
    rows[#rows + 1] = { title = "Extension list", subtitle = "Refreshed when you open Browse, at most once an hour and only when Wi-Fi is on" }
    return "Extension repos", rows
end

KINDS.suwayomi = function(self, app)
    -- `own`: what the reader entered. `cfg`: the server in use, which is the
    -- KomaHon server (shared, no login) while no own address is set.
    local own = {}
    for k, v in pairs(app.settings:readSetting("suwayomi") or {}) do own[k] = v end
    local cfg, shared = app:suwayomiConfig()
    local has_default = dofile(app.HERE .. "suwayomi.lua").defaultUrl() ~= nil
    local function save(field, value)
        own[field] = value ~= "" and value or nil
        app:setSuwayomiServer(own)
        self:refresh()
    end
    local cached = app.settings:readSetting("suwayomi_sources") or {}
    local rows = { header("Server") }
    if shared then
        rows[#rows + 1] = { title = "Using the KomaHon server", icon = "info",
            subtitle = "Shared by all readers, no login. Mihon extensions run on it." }
    elseif not cfg then
        rows[#rows + 1] = { title = "No server", icon = "info", subtitle = "Sources come from a Suwayomi server" }
    end
    rows[#rows + 1] = action(own.url and "Server URL" or "Use your own server", own.url or "e.g. http://192.168.1.10:4567", function()
        app:input("Suwayomi URL", own.url or "http://", function(t)
            t = t:gsub("%s+", ""):gsub("/+$", "")
            if t == "http://" or t == "https://" then t = "" end
            save("url", t)
        end)
    end, "public")
    if own.url then
        rows[#rows + 1] = action("Username (Basic auth)", own.username or "none", function()
            app:input("Username", own.username or "", function(t) save("username", t) end)
        end)
        rows[#rows + 1] = action("Password", own.password and "••••••" or "none", function()
            app:input("Password", "", function(t) save("password", t) end, { password = true })
        end)
        rows[#rows + 1] = action("Login type", ({ basic = "Basic auth", ui_login = "Web UI login (JWT)", none = "No login" })[own.auth_mode or (own.username and "basic" or "none")],
            function()
                app:menu("Suwayomi login type", {
                    { text = "Basic auth (server.conf authMode = basic_auth)", callback = function() save("auth_mode", "basic") end },
                    { text = "Web UI login (authMode = ui_login)", callback = function() save("auth_mode", "ui_login") end },
                    { text = "No login", callback = function() save("auth_mode", "none") end },
                })
            end)
        rows[#rows + 1] = action(has_default and "Use the KomaHon server" or "Disconnect",
            has_default and "Forget your own server's address and login" or nil, function()
                app:confirm(has_default and "Go back to the KomaHon server?\nYour own server's address and login are forgotten here."
                    or "Disconnect from your Suwayomi server?", has_default and "Use it" or "Disconnect", function()
                    app:setSuwayomiServer(nil)
                    self:refresh()
                end)
            end, "close")
    end
    rows[#rows + 1] = header("Status")
    rows[#rows + 1] = action("Test connection and load sources", #cached .. " source(s) cached", function()
        if not cfg then return app:message("Set the server URL first.") end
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
    end, "sync")
    rows[#rows + 1] = header("Help")
    rows[#rows + 1] = { title = "Suwayomi runs real Mihon extensions",
        subtitle = "Your own: self-host it (Docker) on a PC/NAS/VPS; see SUWAYOMI.md" }
    return "Suwayomi server", rows
end

KINDS.trackers = function(self, app)
    local ok, Trackers = pcall(dofile, app.HERE .. "trackers/init.lua")
    local rows = { toggle(app, "tracker_auto_update", "Update trackers after reading"), header("Services") }
    if not ok or type(Trackers) ~= "table" then
        rows[#rows + 1] = { title = "Trackers unavailable", subtitle = tostring(Trackers) }
        return "Tracking", rows
    end
    local creds = app.settings:readSetting("trackers") or {}
    for _, t in ipairs(Trackers.list()) do
        -- A login that expired and could not be renewed leaves an empty
        -- record: that is "logged out".
        local logged = Trackers.isLoggedIn(t.id, creds[t.id])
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

-- Downloads and storage: where chapters go (and moving them), the Kobo
-- library, parallel downloads, what happens after reading and while reading.
local function ahead_text(app)
    local v = app:pref("download_ahead")
    if v == 0 or v == false then return "Off" end
    if tonumber(v) then return v .. (v == 1 and " chapter" or " chapters") end
    return "Automatic"
end
local function after_text(app)
    local v = app:pref("keep_read_chapters")
    if v == false or v == nil then return "Keep all" end
    if tonumber(v) == 0 then return "Delete when I leave the chapter" end
    return "Keep the last " .. v .. " read"
end

-- Change where new downloads go; with chapters already downloaded, offer to
-- move them there (App:planMove / App:moveStep).
local function change_folder(self, app, path)
    local current = app:downloadDir():gsub("/+$", "")
    path = app.koboFolder(path, app:pref("show_in_kobo_library") == true)
    if path == current then return end
    if app.queue and app.queue:running() > 0 then
        return app:message("Downloads are running.\nPause or wait for them, then change the place.")
    end
    local function just_set()
        app.settings:saveSetting("download_dir", path); app:saveSettings()
        app:message("New downloads go to " .. path .. ".\nChapters already downloaded stay where they are and still open.")
        if not self.closed then self:refresh() end
    end
    local plan = app:planMove(path)
    if not plan or #plan.files == 0 then
        app.settings:saveSetting("download_dir", path); app:saveSettings()
        app:toast("New downloads go to " .. path)
        if not self.closed then self:refresh() end
        return
    end
    local size = Storage.size(plan.bytes)
    local function move()
        if plan.missing then
            return app:message("Not enough room on the new place.\nMoving needs " .. Storage.size(plan.bytes) ..
                "; " .. Storage.size(plan.missing) .. " more is needed. Nothing was moved.")
        end
        local Popup = dofile(app.HERE .. "ui/progresspopup.lua")
        local popup = Popup.show{ title = "Moving downloads", detail = "0 of " .. #plan.files .. " files" }
        local function step()
            local ok, done, err = pcall(app.moveStep, app, plan)
            if not ok then done, err = false, done end
            if err then
                popup:dismiss()
                app.settings:saveSetting("download_dir", plan.old); app:saveSettings()
                for entry in pairs(plan.touched or {}) do app:save(entry) end
                if plan.queue_changed then app.queue:_save() end
                return app:message("Could not move everything:\n" .. tostring(err) ..
                    "\nWhat was moved opens from its new place; the rest is still in " .. plan.old .. ".")
            end
            if done then
                popup:dismiss()
                app.settings:saveSetting("download_dir", path); app:saveSettings()
                app:message("Moved " .. #plan.files .. " files (" .. size .. ") to " .. path .. ".")
                if not self.closed then self:refresh() end
                return
            end
            popup:update(plan.index .. " of " .. #plan.files .. " files", plan.index / #plan.files)
            UIManager:nextTick(step)
        end
        UIManager:nextTick(step)
    end
    app:menu("Move the " .. plan.chapters .. " downloaded chapter" .. (plan.chapters == 1 and "" or "s") ..
        " (" .. size .. ") to " .. path .. "?", {
        { text = "Move them (" .. size .. ")", callback = move },
        { text = "Leave them, new downloads only", callback = just_set },
        { text = "Cancel" },
    })
end

KINDS.storage = function(self, app)
    local current = app:downloadDir():gsub("/+$", "")
    local volumes = Storage.volumes()
    local here = Storage.volumeOf(volumes, current)
    local rows = { header("Save downloads to") }
    for _, v in ipairs(volumes) do
        local on_it = here == v
        rows[#rows + 1] = {
            title = v.label,
            subtitle = Storage.freeText(v) .. " · " .. (on_it and current or v.folder),
            radio = function() return on_it end,
            cb = function() if not on_it then change_folder(self, app, v.folder) end end,
        }
    end
    if #volumes < 2 and #Storage.candidates() > 1 then
        rows[#rows + 1] = { title = "No SD card found", subtitle = "Insert one and come back to save downloads on it" }
    end
    rows[#rows + 1] = action("Other folder…", here and "Any folder, by its full path" or current, function()
        app:input("Download folder (absolute path)", current, function(path)
            path = path:match("^%s*(.-)%s*$"):gsub("/+$", "")
            if path:sub(1, 1) ~= "/" or path == "" or path:find("/%.%./") or path:find("/%.%.$") then
                return app:message("Choose an absolute path to a dedicated manga folder.")
            end
            change_folder(self, app, path)
        end)
    end, "folder")
    if not here then
        rows[#rows + 1] = { title = current, subtitle = Storage.freeText(Storage.space(current)) }
    end
    if require("device"):isKobo() then
        local shown = app:pref("show_in_kobo_library") and true or false
        rows[#rows + 1] = {
            title = "Kobo library",
            subtitle = shown and "Shown in the Kobo library" or "Hidden from the Kobo library",
            check = function() return app:pref("show_in_kobo_library") and true or false end,
            cb = function()
                local want = not app:pref("show_in_kobo_library")
                app:setPref("show_in_kobo_library", want)
                local ok, err = app:applyDownloadFolder()
                if not ok then
                    app:setPref("show_in_kobo_library", not want)
                    app:message("Could not move the downloads:\n" .. tostring(err))
                end
                self:refresh()
            end }
    end
    rows[#rows + 1] = header("Downloading")
    rows[#rows + 1] = choice(self, app, { title = "Parallel downloads", get = function() return app:pref("parallel_downloads") end,
        set = function(v) app:setPref("parallel_downloads", v) end, options = {
            { value = 1, label = "1 chapter at a time" },
            { value = 2, label = "2 chapters at a time", sub = "More at once loads the shared server" },
            { value = 3, label = "3 chapters at a time", sub = "More at once loads the shared server" } } })
    rows[#rows + 1] = toggle(app, "finish_downloads_before_sleep", "Finish downloads before sleeping",
        "Closing the cover waits until they are done (30 min at most, online). The power button sleeps at once")
    rows[#rows + 1] = toggle(app, "wifi_after_sleep", "Wi-Fi back on after sleep",
        "Only if it was on before sleeping")
    rows[#rows + 1] = header("Chapters")
    rows[#rows + 1] = { title = "After reading", subtitle = after_text(app), more = true, cb = function()
        app:open("options", { kind = "choice", on_change = self.on_change, spec = { title = "After reading",
            get = function() return app:pref("keep_read_chapters") end,
            set = function(v) app:setPref("keep_read_chapters", v) end, options = {
                { value = false, label = "Keep all", sub = "Read chapters stay downloaded" },
                { value = 0, label = "Delete when I leave the chapter" },
                { value = 1, label = "Keep the last 1 read", sub = "Older read chapters are deleted when you finish one" },
                { value = 2, label = "Keep the last 2 read" }, { value = 3, label = "Keep the last 3 read" },
                { value = 5, label = "Keep the last 5 read" }, { value = 10, label = "Keep the last 10 read" } } } })
    end }
    rows[#rows + 1] = { title = "Download ahead", subtitle = ahead_text(app), more = true, cb = function()
        app:open("options", { kind = "choice", on_change = self.on_change, spec = { title = "Download ahead",
            get = function() return app:pref("download_ahead") end,
            set = function(v) app:setPref("download_ahead", v) end, options = {
                { value = 0, label = "Off" },
                { value = "auto", label = "Automatic", sub = "The next 1 to 3 chapters by length; removed a day after reading" },
                { value = 1, label = "1 chapter" }, { value = 2, label = "2 chapters" }, { value = 3, label = "3 chapters" },
                { value = 4, label = "4 chapters" }, { value = 5, label = "5 chapters" } } } })
    end }
    rows[#rows + 1] = header("Storage")
    rows[#rows + 1] = page(app, "Clean up storage", "Downloaded manga by size · delete read chapters", "cleanup", "delete")
    rows[#rows + 1] = action("Clear cover cache", nil, function()
            app:confirm("Delete cached cover images? Library covers download again when shown.", "Clear", function()
                local lfs = require("libs/libkoreader-lfs")
                local dir = app.covers.dir
                local n = 0
                for f in lfs.dir(dir) do
                    if f:match("^[0-9a-f]+%.%a+$") then os.remove(dir .. "/" .. f); n = n + 1 end
                end
                os.remove(dir .. "/fail-log.json")
                app.covers.fail_log, app.covers.failed = nil, {}
                app.cover_repair_tried = nil
                app:toast(n .. " file(s) removed")
            end)
        end, "delete")
    return "Downloads and storage", rows
end

-- Clean up storage: downloaded manga by size, with "Delete read chapters".
-- Sizes are read a few files at a time between repaints (FAT is slow), and
-- per manga only { key, bytes, count } is kept, on this screen.
Options.SCAN_FILES = 60 -- chapter files measured per slice

local function start_scan(app)
    local scan = { keys = {}, i = 1, list = {}, bytes = 0, count = 0 }
    for key, entry in pairs(app.library) do
        if type(entry.downloads) == "table" and next(entry.downloads) then scan.keys[#scan.keys + 1] = key end
    end
    return scan
end

local function sort_scan(scan)
    table.sort(scan.list, function(a, b)
        if a.bytes ~= b.bytes then return a.bytes > b.bytes end
        return a.key < b.key
    end)
end

-- One slice; true once every manga is measured.
local function scan_step(app, scan, budget)
    local files = 0
    while scan.i <= #scan.keys do
        local key = scan.keys[scan.i]
        scan.i = scan.i + 1
        local entry = app.library[key]
        if entry then
            local bytes, count = app:downloadUsage(entry)
            files = files + count
            if count > 0 then
                scan.list[#scan.list + 1] = { key = key, bytes = bytes, count = count }
                scan.bytes, scan.count = scan.bytes + bytes, scan.count + count
            end
        end
        if files >= budget and scan.i <= #scan.keys then return false end
    end
    scan.keys = nil
    sort_scan(scan)
    scan.done = true
    return true
end

function Options:runScan()
    local scan = self.scan
    if self.closed or not scan or scan.done then return end
    if scan_step(self.app, scan, self.SCAN_FILES or Options.SCAN_FILES) then
        if not self.closed then self:refresh() end
    else
        require("ui/uimanager"):scheduleIn(0.01, function() if self.scan == scan then self:runScan() end end)
    end
end

-- A manga's downloads changed: measure it again (only it).
function Options:rescanEntry(key)
    local scan = self.scan
    if not (scan and scan.done) then self.scan = nil; return end
    for i, item in ipairs(scan.list) do
        if item.key == key then
            scan.bytes, scan.count = scan.bytes - item.bytes, scan.count - item.count
            table.remove(scan.list, i)
            break
        end
    end
    local entry = self.app.library[key]
    if entry then
        local bytes, count = self.app:downloadUsage(entry)
        if count > 0 then
            scan.list[#scan.list + 1] = { key = key, bytes = bytes, count = count }
            scan.bytes, scan.count = scan.bytes + bytes, scan.count + count
            sort_scan(scan)
        end
    end
end

local function chapters_text(n) return n .. " chapter" .. (n == 1 and "" or "s") end

KINDS.cleanup = function(self, app)
    if not self.scan then
        self.scan = start_scan(app)
        require("ui/uimanager"):nextTick(function() self:runScan() end)
    end
    local scan = self.scan
    local queue = app.queue
    local rows = {
        { title = "Used by downloads", icon = "download", subtitle = scan.done
            and (Storage.size(scan.bytes) .. " · " .. chapters_text(scan.count) .. " of " .. #scan.list .. " manga")
            or ("Measuring… " .. math.min(scan.i - 1, #scan.keys) .. " of " .. #scan.keys .. " manga") },
        { title = "Free space", icon = "storage", subtitle = Storage.freeText(Storage.space(app:downloadDir())) },
    }
    if queue and queue.storage_full and queue:isPaused() then
        rows[#rows + 1] = action("Resume downloads", "Paused because the storage was full", function()
            app:resumeDownloads()
            app:toast("Downloads resumed")
        end, "play")
    end
    rows[#rows + 1] = action("Delete read chapters", "Downloads of read chapters in every manga (not bookmarked ones)", function()
        local plan, bytes, count = {}, 0, 0
        for _, entry in pairs(app.library) do
            if type(entry.downloads) == "table" and next(entry.downloads) and entry.read and next(entry.read) then
                local ids, b = app:readDownloads(entry)
                if #ids > 0 then
                    plan[#plan + 1] = { entry = entry, ids = ids }
                    bytes, count = bytes + b, count + #ids
                end
            end
        end
        if count == 0 then return app:toast("No downloaded chapters are read") end
        app:confirm("Delete " .. count .. " read chapter" .. (count == 1 and "" or "s") .. " of " .. #plan ..
            " manga?\nThis frees " .. Storage.size(bytes) .. ".", "Delete", function()
            local deleted = 0
            for _, p in ipairs(plan) do deleted = deleted + app:deleteDownloads(p.entry, p.ids, true) end
            plan = nil
            app:toast(chapters_text(deleted) .. " deleted")
            self.scan = nil
            if not self.closed then self:refresh() end
        end)
    end, "delete")
    if not scan.done then return "Clean up storage", rows end
    rows[#rows + 1] = header(#scan.list > 0 and "Downloaded manga, largest first" or "No downloaded chapters")
    for _, item in ipairs(scan.list) do
        local key = item.key
        local entry = app.library[key]
        if entry then
            local title = tostring(entry.manga and entry.manga.title or key)
            rows[#rows + 1] = { title = title, icon = "delete",
                subtitle = Storage.size(item.bytes) .. " · " .. chapters_text(item.count) ..
                    (entry.favorite and "" or " · not in library"),
                cb = function()
                    app:confirm("Delete " .. item.count .. " downloaded chapter" .. (item.count == 1 and "" or "s") ..
                        " of \"" .. title .. "\"?\nThis frees " .. Storage.size(item.bytes) .. "." ..
                        (entry.favorite and " The manga stays in the library." or ""), "Delete", function()
                        local deleted = app:deleteAllDownloads(entry)
                        app:toast(chapters_text(deleted) .. " deleted")
                        self:rescanEntry(key)
                        if not self.closed then self:refresh() end
                    end)
                end }
        end
    end
    return "Clean up storage", rows
end

KINDS.data = function(self, app)
    local sync_cfg = app.settings:readSetting("syncyomi") or {}
    local last = app.settings:readSetting("last_sync")
    return "Data and storage", {
        header("Backup (Mihon compatible .tachibk)"),
        action("Create backup", app:downloadDir() .. "/backups", function() app:open("backup", { mode = "create" }) end, "storage"),
        action("Restore backup", "From a Mihon .tachibk file, your phone or a link", function() app:open("backup", { mode = "restore" }) end, "history"),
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
    -- The pager row is m.pager_h tall and sits right above the footer.
    local bottom = m.h - footer_h - m.pager_h
    local row_h, head_h, sub_h = S(50), S(34), S(62)
    local pages, cur, used, rh_need = {}, {}, 0, 0
    local function height(row) return row.header and head_h or (row.subtitle and sub_h or row_h) end
    for i, row in ipairs(rows) do
        local rh = height(row)
        -- a header never ends a page: it moves along with the row after it
        rh_need = rh + ((row.header and rows[i + 1]) and height(rows[i + 1]) or 0)
        if used + rh_need > bottom - y and #cur > 0 then pages[#pages + 1] = cur; cur, used = {}, 0 end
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
                local icon = row.check and (on == "excluded" and "checkbox_excluded" or on and "checkbox" or "checkbox_blank")
                    or (on and "radio_on" or "radio_off")
                self:icon(icon, m.w - m.pad - S(26), ry + math.floor((rh - S(26)) / 2), S(26))
                right_w = S(36)
                local suffix = row.suffix and row.suffix()
                if suffix then
                    self:text(suffix, m.w - m.pad - S(26) - S(30), ry, S(24), { size = 18, bold = true, h = rh })
                    right_w = right_w + S(30)
                end
            end
            if row.more then
                self:text("›", m.w - m.pad - S(26), ry, S(26), { size = 24, bold = true, h = rh })
                right_w = S(36)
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
