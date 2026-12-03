-- Browse tab: Sources | Extensions | Migrate, like Mihon.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Browse = Kit.Screen:extend{ name = "mangalibrary_browse" }

local LANG = { all = "Multi", en = "English", es = "Español", ["es-la"] = "Español (LatAm)",
    ["pt-br"] = "Português (BR)", pt = "Português", fr = "Français", de = "Deutsch", it = "Italiano",
    ja = "日本語", ko = "한국어", zh = "中文", ru = "Русский", id = "Indonesia", vi = "Tiếng Việt",
    tr = "Türkçe", ar = "العربية", pl = "Polski", th = "ไทย" }
Browse.LANG = LANG

function Browse:setup()
    self.page = 1
    -- Mihon opens Browse on Sources; the other tabs are a tap away.
    self.tab = (self.opts and self.opts.tab) or 1
    -- Read the server's extension and source lists again at most every
    -- 12 h, only when already online (never brings Wi-Fi up).
    local ext = self.app.extensions
    if ext and ext.checkUpdates then
        ext:checkUpdates(function(_, _, _, checked)
            if checked and not self.closed then self:refresh() end
        end)
    end
end

function Browse:build()
    local app, m = self.app, self.m
    local actions = {}
    if self.tab == 1 then
        actions = {
            { icon = "search", cb = function() self:globalSearch() end },
            { icon = "public", cb = function() app:open("options", { kind = "languages" }) end },
        }
    elseif self.tab == 2 then
        actions = {
            { icon = "search", cb = function() self:askExtensionSearch() end },
            { icon = "refresh", cb = function() self:refreshExtensions() end },
            { icon = "menu", cb = function() self:extensionMenu() end },
        }
        self:wantExtensions()
    end
    local y = self:topBar{ title = "Browse", subtitle = self.status, actions = actions }
    y = y + self:tabStrip({ { label = "Sources" }, { label = "Extensions" }, { label = "Migrate" } }, self.tab, y,
        function(i)
            self.tab, self.page = i, 1
            self.nsfw_hint = nil -- opening a tab is a new visit (nsfwHintRow)
            self:refresh()
        end, { fill = true })
    local nav_y = m.h - m.nav_h
    local pager_h = m.pager_h
    local rows
    if self.tab == 1 then rows = self:sourceRows()
    elseif self.tab == 2 then rows = self:extensionRows()
    else rows = self:migrateRows() end
    self:buildRows(rows, y, nav_y - pager_h - y)
    self:pager(self.page, self.total_pages or 1, nav_y - pager_h, function(p) self:goPage(p) end)
    self:bottomNav("browse", function(id) app:showTab(id) end)
end

-- Generic paged row list: rows are {header=} or {title, subtitle, right, cb, hold, button={label,cb}}
function Browse:buildRows(rows, y, h)
    local m = self.m
    local row_h, head_h = S(58), S(32)
    -- Split into pages by height.
    local pages, cur, used = {}, {}, 0
    for _, row in ipairs(rows) do
        local rh = row.header and head_h or row_h
        if used + rh > h - S(4) and #cur > 0 then
            pages[#pages + 1] = cur; cur, used = {}, 0
        end
        cur[#cur + 1] = row; used = used + rh
    end
    if #cur > 0 then pages[#pages + 1] = cur end
    self.total_pages = math.max(1, #pages)
    self.page = math.max(1, math.min(self.page, self.total_pages))
    if #rows == 0 then
        return self:centerMessage(self.empty_text or "Nothing here.", y, h)
    end
    local ry = y
    for _, row in ipairs(pages[self.page] or {}) do
        if row.header then
            self:text(row.header, m.pad, ry + S(6), m.w - 2 * m.pad, { size = 13, bold = true, color = Kit.DARK })
            ry = ry + head_h
        else
            local right_w = 0
            if row.button then
                local bw = math.max(S(84), self:measure(row.button.label, 14, true) + S(24))
                self:button(row.button.label, m.w - m.pad - bw, ry + S(12), bw, row_h - S(24), row.button.cb,
                    row.button.style or "outline")
                right_w = bw + m.pad
            end
            if row.right then
                local rw = self:measure(row.right, 13, true) + S(4)
                self:text(row.right, m.w - m.pad - right_w - rw, ry, rw, { size = 13, bold = true, h = row_h })
                right_w = right_w + rw + m.pad
            end
            local x = m.pad
            if row.icon then
                self:icon(row.icon, x, ry + math.floor((row_h - S(26)) / 2), S(26))
                x = x + S(26) + m.pad
            end
            local tw = m.w - x - m.pad - right_w
            if row.subtitle then
                self:text(row.title, x, ry + S(8), tw, { size = 15, bold = true })
                self:text(row.subtitle, x, ry + S(32), tw, { size = 12, color = Kit.DARK })
            else
                self:text(row.title, x, ry, tw, { size = 15, bold = true, h = row_h })
            end
            self:rect(x, ry + row_h - 1, m.w - x - m.pad, 1, Kit.LIGHT)
            if row.cb or row.hold then
                self:hit(0, ry, m.w - right_w, row_h, row.cb, row.hold)
            end
            ry = ry + row_h
        end
    end
end

function Browse:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
end

-- "N more hidden (18+)" row: lists that drop 18+ entries say so, so a
-- source flagged 18+ (e.g. by Keiyoushi) does not look missing. Shown only on
-- the first NSFW_HINT_VISITS visits of each list (pref nsfw_hint_seen =
-- { [list] = visits }), never again after that. `visit` is the screen; the
-- first call per visit counts it, redraws and page flips reuse the answer.
-- Visits where nothing is hidden do not count.
Browse.NSFW_HINT_VISITS = 3
function Browse.nsfwHintAllowed(app, visit, list)
    visit.nsfw_hint = visit.nsfw_hint or {}
    local allowed = visit.nsfw_hint[list]
    if allowed == nil then
        local seen = app:pref("nsfw_hint_seen") or {}
        local n = tonumber(seen[list]) or 0
        allowed = n < Browse.NSFW_HINT_VISITS
        if allowed then
            local copy = {}
            for k, v in pairs(seen) do copy[k] = v end
            copy[list] = n + 1
            app:setPref("nsfw_hint_seen", copy)
        end
        visit.nsfw_hint[list] = allowed
    end
    return allowed
end

-- Row for buildRows, or nil. on_show runs after show_nsfw is turned on
-- (default: refresh the list).
function Browse:nsfwHintRow(list, hidden, what, on_show)
    local app = self.app
    if hidden <= 0 or app:pref("show_nsfw") or not Browse.nsfwHintAllowed(app, self, list) then return nil end
    local function show()
        app:setPref("show_nsfw", true)
        if on_show then on_show() elseif not self.closed then self:refresh() end
    end
    return { title = hidden .. " more hidden (18+)", icon = "info",
        subtitle = what .. " marked 18+ (also a setting in Settings)",
        button = { label = "Show", cb = show }, cb = show, nsfw_hint = hidden }
end

-- Sources -----------------------------------------------------------------
function Browse:langEnabled(lang)
    local langs = self.app:pref("browse_langs") or {}
    if next(langs) == nil then return true end
    return langs[lang or "en"] or langs.all and lang == "all" or false
end

function Browse:sourceRows()
    local app = self.app
    local rows = {}
    local hint_at = 1 -- the hint goes first, where people look (nsfwHintRow)
    local last = app.settings:readSetting("last_used_source")
    local pinned = app.settings:readSetting("pinned_sources") or {}
    local function row(source)
        return { title = source.name, subtitle = (LANG[source.lang] or source.lang or "") ..
            (source.nsfw and " · 18+" or ""),
            button = source.supports_latest and { label = "Latest", cb = function() self:openSource(source, "latest") end } or nil,
            cb = function() self:openSource(source, "popular") end,
            hold = function() self:sourceMenu(source) end }
    end
    local function shown(id) return app.sources[id] and not app:sourceHidden(app.sources[id]) end
    if last and shown(last) then
        rows[#rows + 1] = { header = "Last used" }
        rows[#rows + 1] = row(app.sources[last])
    end
    local pinned_rows = {}
    for id in pairs(pinned) do
        if shown(id) then pinned_rows[#pinned_rows + 1] = app.sources[id] end
    end
    if #pinned_rows > 0 then
        table.sort(pinned_rows, function(a, b) return a.name < b.name end)
        rows[#rows + 1] = { header = "Pinned" }
        for _, s in ipairs(pinned_rows) do rows[#rows + 1] = row(s) end
    end
    local current_lang
    local show_nsfw = app:pref("show_nsfw")
    local hidden = 0
    for _, source in ipairs(app:sourceList()) do
        if self:langEnabled(source.lang) then
            if show_nsfw or not source.nsfw then
                if source.lang ~= current_lang then
                    current_lang = source.lang
                    rows[#rows + 1] = { header = LANG[current_lang] or current_lang or "Other" }
                end
                rows[#rows + 1] = row(source)
            else
                hidden = hidden + 1
            end
        end
    end
    local hint = self:nsfwHintRow("sources", hidden, "Installed sources")
    if hint then table.insert(rows, hint_at, hint) end
    self.empty_text = "No sources for the selected languages."
    if not next(app.sources) then
        -- First start, or nothing read from the server yet.
        local cfg, shared = app:suwayomiConfig()
        if cfg then
            rows[#rows + 1] = { title = "Load sources", icon = "refresh",
                subtitle = "From " .. (shared and "the KomaHon server" or "your Suwayomi server") .. " (turns Wi-Fi on if needed)",
                cb = function() self:loadExtensions() end }
            rows[#rows + 1] = { title = "More sources", icon = "extension", subtitle = "Install Mihon extensions in the Extensions tab",
                cb = function() self.tab, self.page = 2, 1; self:refresh() end }
        else
            self.empty_text = "No sources.\nConnect a Suwayomi server in Settings."
        end
    end
    if #app.source_errors > 0 then
        rows[#rows + 1] = { header = "Problems" }
        rows[#rows + 1] = { title = #app.source_errors .. " source(s) failed to load", icon = "error",
            cb = function() app:message(table.concat(app.source_errors, "\n")) end }
    end
    return rows
end

function Browse:openSource(source, mode)
    self.app.settings:saveSetting("last_used_source", source.id)
    self.app:open("source", { source = source, mode = mode })
end

function Browse:sourceMenu(source)
    local app = self.app
    local pinned = app.settings:readSetting("pinned_sources") or {}
    app:menu(source.name, {
        { text = pinned[source.id] and "Unpin" or "Pin", callback = function()
            pinned[source.id] = not pinned[source.id] or nil
            app.settings:saveSetting("pinned_sources", pinned)
            self:refresh()
        end },
        { text = app:skipsSourceInUpdates(source.id) and "Include in library updates" or "Skip in library updates",
            callback = function()
                local skip = not app:skipsSourceInUpdates(source.id)
                app:setSkipSourceInUpdates(source.id, skip)
                app:toast(skip and "Library updates skip this source" or "Library updates include this source")
            end },
        { text = "Popular", callback = function() self:openSource(source, "popular") end },
        { text = "Latest", enabled = source.supports_latest == true, callback = function() self:openSource(source, "latest") end },
        { text = "Search", callback = function() self:openSource(source, "search") end },
    })
end

-- Second tap on the Browse tab: search all sources.
function Browse:onTabReselect() self:globalSearch() end

function Browse:globalSearch()
    local app = self.app
    app:input("Global search", not app:pref("incognito") and app.settings:readSetting("last_global_query") or "", function(text)
        text = text:match("^%s*(.-)%s*$")
        if text == "" then return end
        -- Incognito mode keeps no search terms.
        if not app:pref("incognito") then app.settings:saveSetting("last_global_query", text) end
        app:open("globalsearch", { query = text })
    end, { hint = "Search all sources" })
end

-- Extensions ----------------------------------------------------------------
function Browse:extensionRows()
    local app = self.app
    local rows = {}
    local list = app.extensions:list()
    local updates, installed, available = {}, {}, {}
    local show_nsfw = app:pref("show_nsfw")
    local cfg, shared = app:suwayomiConfig()
    local hidden = 0
    -- Search box: by name, case-insensitive. A search looks through every
    -- language (the language filter only shortens the plain list).
    local query = (self.ext_query or ""):lower()
    local searching = query ~= ""
    local matches = 0
    for _, ext in ipairs(list) do
        if searching and not tostring(ext.name or ""):lower():find(query, 1, true) then
            -- not what was searched for
        elseif ext.has_update then updates[#updates + 1] = ext; matches = matches + 1
        elseif ext.installed and app:hiddenExtensions()[ext.suwayomi and ext.suwayomi.pkgName or ""] then
            -- listed under "Hidden sources"
        elseif ext.installed then installed[#installed + 1] = ext; matches = matches + 1
        elseif searching or self:langEnabled(ext.lang) then
            matches = matches + 1
            if show_nsfw or not ext.nsfw then available[#available + 1] = ext else hidden = hidden + 1; matches = matches - 1 end
        end
    end
    local function ext_row(ext)
        local sub = (LANG[ext.lang] or ext.lang or "") .. "  v" .. tostring(ext.version or "?")
        if ext.nsfw then sub = sub .. " · 18+" end
        local button
        if ext.has_update then
            button = { label = "Update", style = "filled", cb = function() self:install(ext) end }
        elseif ext.installed then
            -- On the KomaHon server (and without a login) other readers use the
            -- extension too: it is only hidden on this device.
            button = { label = app.extensions:owner() and "Uninstall" or "Remove", style = "text",
                cb = function() self:removeExtension(ext) end }
        else
            button = { label = "Install", cb = function() self:install(ext) end }
        end
        return { title = ext.name, subtitle = sub, icon = "extension", button = button,
            cb = function() self:extensionInfo(ext) end }
    end
    if not cfg then
        rows[#rows + 1] = { title = "Connect a Suwayomi server", icon = "sync",
            subtitle = "Sources are Mihon extensions running on one",
            cb = function() app:open("options", { kind = "suwayomi" }) end }
        self.empty_text = "No extensions."
        return rows
    end
    -- While searching: what was searched for, and Clear (the search itself
    -- is the icon in the top bar).
    if searching then rows[#rows + 1] = self:extSearchRow(matches) end
    rows[#rows + 1] = self:repoRow()
    -- Right below it, on the first page: the available list can be
    -- hundreds of rows long, a hint at its end is never seen.
    rows[#rows + 1] = self:nsfwHintRow("extensions", hidden, "Extensions")
    if not app.extensions:hasFullList() and not self.status then
        -- Only the installed ones are known (first start, or offline).
        rows[#rows + 1] = { title = "Load the extension list", icon = "refresh",
            subtitle = "From " .. (shared and "the KomaHon server" or "your Suwayomi server") .. " (turns Wi-Fi on if needed)",
            cb = function() self:loadExtensions() end }
    end
    -- Library manga whose source is not installed, and the server has its extension.
    local missing = (not searching and app.missingExtensions) and app:missingExtensions() or {}
    if #missing > 0 then
        rows[#rows + 1] = { header = "Missing for your library (" .. #missing .. ")" }
        rows[#rows + 1] = { title = #missing == 1 and "1 extension" or (#missing .. " extensions"),
            subtitle = "Sources of manga in your library", icon = "extension",
            button = { label = "Install all", style = "filled", cb = function() self:installMissing() end },
            cb = function() self:installMissing() end }
    end
    if #updates > 0 then
        rows[#rows + 1] = { header = "Updates pending (" .. #updates .. ")" }
        if #updates > 1 then
            rows[#rows + 1] = { title = #updates .. " updates", subtitle = "The server updates them", icon = "refresh",
                button = { label = "Update all", style = "filled", cb = function() self:refreshExtensions() end },
                cb = function() self:refreshExtensions() end }
        end
        for _, e in ipairs(updates) do rows[#rows + 1] = ext_row(e) end
    end
    if #installed > 0 then
        rows[#rows + 1] = { header = "Installed" }
        for _, e in ipairs(installed) do rows[#rows + 1] = ext_row(e) end
    end
    if not searching then
        local names = {}
        for pkg, name in pairs(app:hiddenExtensions()) do names[#names + 1] = { pkg = pkg, name = tostring(name) } end
        table.sort(names, function(a, b) return a.name:lower() < b.name:lower() end)
        if #names > 0 then
            rows[#rows + 1] = { header = "Hidden sources (" .. #names .. ")" }
            for _, h in ipairs(names) do
                rows[#rows + 1] = { title = h.name, subtitle = "Hidden on this device", icon = "extension",
                    button = { label = "Restore", style = "text", cb = function() self:restoreExtension(h) end },
                    cb = function() self:restoreExtension(h) end }
            end
        end
    end
    local lang
    for _, e in ipairs(available) do
        if e.lang ~= lang then
            lang = e.lang
            rows[#rows + 1] = { header = "Available · " .. (LANG[lang] or lang or "?") }
        end
        rows[#rows + 1] = ext_row(e)
    end
    self.empty_text = "No extensions."
    if searching and matches <= 0 then
        rows[#rows + 1] = { title = 'Nothing named "' .. self.ext_query .. '"', icon = "info",
            subtitle = "Tap the search icon to try another name" }
    end
    return rows
end

-- The search: the icon in the top bar asks for a name; while a search is
-- on, a row above the list says what was searched for, with Clear.
function Browse:askExtensionSearch()
    self.app:input("Search extensions", self.ext_query or "", function(text) self:searchExtensions(text) end,
        { hint = "Extension name" })
end

function Browse:extSearchRow(count)
    return { icon = "search", title = '"' .. (self.ext_query or "") .. '"',
        subtitle = (count or 0) .. (count == 1 and " extension" or " extensions"),
        button = { label = "Clear", style = "text", cb = function() self:searchExtensions("") end },
        cb = function() self:askExtensionSearch() end }
end

-- The Extensions tab lists every extension of the server from its first
-- open: when only the installed ones are known here, the whole list is read
-- (once per visit, only when already online; offline, a row offers it).
function Browse:wantExtensions()
    local ext = self.app.extensions
    if self.ext_asked or not ext or not ext.ensureList or ext:hasFullList() then return end
    if not ext:isOnline() then return end
    self.ext_asked = true
    self.status = "Loading extensions…"
    -- After this build: the answer may come at once.
    require("ui/uimanager"):nextTick(function()
        ext:ensureList(function(err)
            self.status = nil
            if err and err ~= "offline" then self.app:toast("Could not load the extensions") end
            if not self.closed then self:refresh() end
        end)
    end)
end

function Browse:searchExtensions(text)
    text = tostring(text or ""):match("^%s*(.-)%s*$")
    self.ext_query = text ~= "" and text or nil
    self.page = 1
    self:refresh()
end

-- "Extension repos" row: the Mihon repos of the Suwayomi server (the options
-- "repos" page lists them).
function Browse.repoSummary(app)
    local ext = app.extensions
    local function n(count, one, many) return count .. " " .. (count == 1 and one or many) end
    local cfg, shared = app:suwayomiConfig()
    if not cfg then return "No Suwayomi server" end
    local where = shared and "the KomaHon server" or "your Suwayomi server"
    local mihon, known = ext:suwayomiRepos()
    if not known and #mihon == 0 then return "Mihon repos on " .. where end
    return n(#mihon, "Mihon repo", "Mihon repos") .. " on " .. where
end

function Browse:repoRow()
    local app = self.app
    local sub = Browse.repoSummary(app)
    local checked = app.extensions:lastChecked()
    if checked then
        local age = math.max(0, os.time() - checked)
        sub = sub .. " · checked " .. (age < 3600 and (math.floor(age / 60) .. " min") or (math.floor(age / 3600) .. " h")) .. " ago"
    end
    return { title = "Extension repos", subtitle = sub, icon = "public",
        cb = function() app:open("options", { kind = "repos" }) end }
end

-- Read the extension and source lists from the server (no updates).
function Browse:loadExtensions()
    local app = self.app
    app:online(function()
        self.status = "Loading extensions…"
        if not self.closed then self:refresh() end
        app.extensions:loadList(function(err)
            self.status = nil
            if err then app:message("Could not load the extensions:\n" .. tostring(err)) end
            if not self.closed then self:refresh() end
        end)
    end)
end

-- Installing, updating and removing need the server: with Wi-Fi off KOReader
-- is asked to connect (its own network list) and the work goes on after.
function Browse:install(ext)
    local app = self.app
    app:online(function()
        self.status = (ext.installed and "Updating " or "Installing ") .. ext.name .. "…"
        if not self.closed then self:refresh() end
        app.extensions:install(ext, function(err)
            self.status = nil
            if err then app:message("Could not " .. (ext.installed and "update " or "install ") .. ext.name .. ":\n" .. tostring(err)) end
            if not self.closed then self:refresh() end
        end)
    end)
end
-- "Install all": the extensions library manga are missing. A page lists them
-- (name, how many manga) to pick from; the chosen ones are installed one
-- after the other on the server, the progress shown per extension.
function Browse:installMissing()
    local app = self.app
    local list, counts = app:missingExtensions()
    if #list == 0 then return end
    local items = {}
    for _, ext in ipairs(list) do items[#items + 1] = { name = ext.name, count = counts[ext.id], ext = ext } end
    app:online(function()
        app:open("ext_install", {
            title = "Missing extensions", items = items, missing = app:unavailableSources(),
            intro = "Manga in your library need these extensions.",
            install = function(item, cb)
                app:installMissingSources(function() end, function(err, installed, failed)
                    if err then return cb(err) end
                    if #failed > 0 then return cb((failed[1]:gsub("^.-: ", ""))) end
                    cb(nil)
                end, { item.ext })
            end,
            on_finish = function()
                if not self.closed then self:refresh() end
            end,
        })
    end, { asked = true })
end
-- "Remove" on an installed extension: really uninstalled on the reader's own
-- server (with a login), else only hidden from this device's lists.
function Browse:removeExtension(ext)
    if self.app.extensions:owner() then return self:uninstall(ext) end
    local app = self.app
    local pkg = ext.suwayomi and (ext.suwayomi.pkgName or ext.suwayomi.pkg)
    if not pkg then return end
    app:confirm("Remove " .. ext.name .. " from your list?\nIt is only hidden on this device: the server keeps the extension"
        .. " and other readers still use it. Manga from it stay in your library and still open.\n"
        .. "You can restore it under Hidden sources.", "Remove", function()
        app:setExtensionHidden(pkg, ext.name, true)
        if not self.closed then self:refresh() end
    end)
end
function Browse:restoreExtension(h)
    self.app:setExtensionHidden(h.pkg, h.name, false)
    self.app:toast(h.name .. " is back in your sources")
    if not self.closed then self:refresh() end
end
function Browse:uninstall(ext)
    local app = self.app
    app:confirm("Uninstall " .. ext.name .. " from your server?\nLibrary entries from it stay, but cannot update.", "Uninstall", function()
        app:online(function()
            app.extensions:uninstall(ext, function(err)
                if err then app:message(tostring(err)) end
                if not self.closed then self:refresh() end
            end)
        end)
    end)
end
function Browse:extensionInfo(ext)
    local e = ext.suwayomi or {}
    local lines = { ext.name, "Language: " .. (LANG[ext.lang] or ext.lang or "?"),
        "Version: " .. tostring(ext.version or "?") }
    if e.pkg then lines[#lines + 1] = "Package: " .. tostring(e.pkg) end
    if type(e.repo) == "string" and e.repo ~= "" then lines[#lines + 1] = "Repo: " .. e.repo end
    lines[#lines + 1] = "\nA Mihon extension. It runs on "
        .. (self.app:suwayomiShared() and "the KomaHon server" or "your Suwayomi server")
        .. ", which also keeps it up to date."
    self.app:message(table.concat(lines, "\n"))
end
-- "Check for updates": the extensions run on the Suwayomi server, so the
-- server is asked to update them; nothing is downloaded to the e-reader.
function Browse:refreshExtensions()
    local app = self.app
    -- Explicit request: bring Wi-Fi up if needed.
    app:online(function()
        self.status = "Checking for extension updates…"
        if not self.closed then self:refresh() end
        app.extensions:updateOnServer(function(err, r)
            self.status = nil
            if err then app:message("Check failed:\n" .. tostring(err))
            elseif #r.failed > 0 then
                app:message((#r.updated > 0 and (Browse.updatedText(#r.updated) .. "\n\n") or "")
                    .. "Could not update:\n" .. table.concat(r.failed, "\n"))
            else app:toast(Browse.updatedText(#r.updated)) end
            if not self.closed then self:refresh() end
        end)
    end)
end
function Browse.updatedText(n)
    if n == 0 then return "All extensions are up to date" end
    return n .. (n == 1 and " extension updated" or " extensions updated")
end
function Browse:extensionMenu()
    local app = self.app
    app:menu("Extensions", {
        { text = "Check for updates", callback = function() self:refreshExtensions() end },
        { text = "Extension repos", callback = function() app:open("options", { kind = "repos" }) end },
        { text = "Suwayomi server", callback = function() app:open("options", { kind = "suwayomi" }) end },
        { text = "Languages", callback = function() app:open("options", { kind = "languages" }) end },
        { text = (app:pref("show_nsfw") and "Hide" or "Show") .. " 18+ sources", callback = function()
            app:setPref("show_nsfw", not app:pref("show_nsfw")); self:refresh() end },
    })
end

-- Migrate ----------------------------------------------------------------------
function Browse:firstEntry(source_id)
    for _, entry in pairs(self.app.library) do
        if entry.favorite and entry.source == source_id then return entry end
    end
end

function Browse:migrateRows()
    local app = self.app
    local counts = {}
    for _, entry in pairs(app.library) do
        if entry.favorite then counts[entry.source] = (counts[entry.source] or 0) + 1 end
    end
    local rows = {}
    local gone = app:goneCount()
    if gone > 0 then
        -- The sources KomaHon once had built in: one list to go through.
        rows[#rows + 1] = { title = "Migrate " .. gone .. " manga from removed sources", icon = "swap",
            subtitle = "Their sources are no longer available", right = tostring(gone),
            cb = function() app:open("migrate", { gone = true }) end }
        rows[#rows + 1] = { header = "By source" }
    end
    local ids = {}
    local names = {}
    for id in pairs(counts) do ids[#ids + 1] = id; names[id] = app:sourceName(id, true) end
    table.sort(ids, function(a, b)
        if names[a]:lower() ~= names[b]:lower() then return names[a]:lower() < names[b]:lower() end
        return a < b
    end)
    for _, id in ipairs(ids) do
        local fix = not app.sources[id] and app:sourceFix(id) or nil
        local row = { title = names[id], right = tostring(counts[id]),
            subtitle = app.sources[id] and "Installed" or (app:sourceGone(id) and app.GONE_TEXT or "Not installed"),
            cb = function() app:open("migrate", { source_id = id }) end }
        if fix then
            row.subtitle = "Source not installed"
                .. (fix.ext and (" · the server has " .. fix.ext.name) or "")
            row.button = { label = "Install source", style = "filled", cb = function()
                app:offerGetSource(self:firstEntry(id), function() if not self.closed then self:refresh() end end,
                    function() if not self.closed then self:refresh() end end)
            end }
        end
        rows[#rows + 1] = row
    end
    self.empty_text = "Add manga to your library first."
    return rows
end

return Browse
