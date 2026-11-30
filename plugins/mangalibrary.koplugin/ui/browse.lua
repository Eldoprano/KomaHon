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
    -- Refresh extension server indexes at most every 12 h, only when already
    -- online (never brings Wi-Fi up).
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
            { icon = "refresh", cb = function() self:refreshExtensions() end },
            { icon = "menu", cb = function() self:extensionMenu() end },
        }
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
        local origin = source.origin == "suwayomi" and " · Suwayomi" or ""
        return { title = source.name, subtitle = (LANG[source.lang] or source.lang or "") .. origin ..
            (source.broken_reason and " · may be blocked" or ""),
            button = source.supports_latest and { label = "Latest", cb = function() self:openSource(source, "latest") end } or nil,
            cb = function() self:openSource(source, "popular") end,
            hold = function() self:sourceMenu(source) end }
    end
    if last and app.sources[last] then
        rows[#rows + 1] = { header = "Last used" }
        rows[#rows + 1] = row(app.sources[last])
    end
    local pinned_rows = {}
    for id in pairs(pinned) do
        if app.sources[id] then pinned_rows[#pinned_rows + 1] = app.sources[id] end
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
    self.empty_text = "No sources for the selected languages.\nInstall some in the Extensions tab."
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
        { text = "Popular", callback = function() self:openSource(source, "popular") end },
        { text = "Latest", enabled = source.supports_latest == true, callback = function() self:openSource(source, "latest") end },
        { text = "Search", callback = function() self:openSource(source, "search") end },
    })
end

-- Second tap on the Browse tab: search all sources.
function Browse:onTabReselect() self:globalSearch() end

function Browse:globalSearch()
    local app = self.app
    app:input("Global search", app.settings:readSetting("last_global_query") or "", function(text)
        text = text:match("^%s*(.-)%s*$")
        if text == "" then return end
        app.settings:saveSetting("last_global_query", text)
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
    local hidden = 0
    for _, ext in ipairs(list) do
        if ext.has_update then updates[#updates + 1] = ext
        elseif ext.installed then installed[#installed + 1] = ext
        elseif self:langEnabled(ext.lang) then
            if show_nsfw or not ext.nsfw then available[#available + 1] = ext else hidden = hidden + 1 end
        end
    end
    local function ext_row(ext)
        local sub = (LANG[ext.lang] or ext.lang or "") .. "  v" .. tostring(ext.version or "?")
        if ext.has_update and ext.update_version then sub = sub .. " → v" .. tostring(ext.update_version) end
        if ext.origin == "suwayomi" then sub = sub .. " · Suwayomi" end
        if ext.nsfw then sub = sub .. " · 18+" end
        if ext.broken_reason then sub = sub .. " · may be blocked" end
        local button
        if ext.has_update then
            button = { label = "Update", style = "filled", cb = function() self:install(ext) end }
        elseif ext.installed then
            if not ext.builtin then
                button = { label = "Uninstall", style = "text", cb = function() self:uninstall(ext) end }
            end
        else
            button = { label = "Install", cb = function() self:install(ext) end }
        end
        return { title = ext.name, subtitle = sub, icon = "extension", button = button,
            cb = function() self:extensionInfo(ext) end }
    end
    rows[#rows + 1] = self:repoRow()
    -- Right below it, on the first page: the available list can be
    -- hundreds of rows long, a hint at its end is never seen.
    rows[#rows + 1] = self:nsfwHintRow("extensions", hidden, "Extensions")
    if #updates > 0 then
        rows[#rows + 1] = { header = "Updates pending (" .. #updates .. ")" }
        if #updates > 1 then
            rows[#rows + 1] = { title = #updates .. " updates", subtitle = "Download all pending updates", icon = "refresh",
                button = { label = "Update all", style = "filled", cb = function() self:updateAll() end },
                cb = function() self:updateAll() end }
        end
        for _, e in ipairs(updates) do rows[#rows + 1] = ext_row(e) end
    end
    if #installed > 0 then
        rows[#rows + 1] = { header = "Installed" }
        for _, e in ipairs(installed) do rows[#rows + 1] = ext_row(e) end
    end
    local lang
    for _, e in ipairs(available) do
        if e.lang ~= lang then
            lang = e.lang
            rows[#rows + 1] = { header = "Available · " .. (LANG[lang] or lang or "?") }
        end
        rows[#rows + 1] = ext_row(e)
    end
    if not app.settings:readSetting("suwayomi") then
        rows[#rows + 1] = { header = "More extensions" }
        rows[#rows + 1] = { title = "Connect a Suwayomi server", icon = "sync",
            subtitle = "Use real Mihon extensions (hundreds of sources)",
            cb = function() app:open("options", { kind = "suwayomi" }) end }
    end
    self.empty_text = "No extensions."
    return rows
end

-- "Extension repos" row: Mihon repos (on the Suwayomi server) and KomaHon's
-- own extension servers, both edited on the options "repos" page.
function Browse.repoSummary(app)
    local ext = app.extensions
    local servers = ext.repos and ext:repos() or {}
    local active = 0
    for _, r in ipairs(servers) do if r.enabled then active = active + 1 end end
    local function n(count, one, many) return count .. " " .. (count == 1 and one or many) end
    local komahon = n(active, "KomaHon server", "KomaHon servers")
    if active ~= #servers then komahon = komahon .. " (" .. #servers - active .. " off)" end
    if not app.settings:readSetting("suwayomi") then
        return "No Suwayomi server for Mihon repos · " .. komahon
    end
    local mihon, known = {}, true
    if ext.suwayomiRepos then mihon, known = ext:suwayomiRepos() end
    if not known and #mihon == 0 then return "Mihon repos on your Suwayomi server · " .. komahon end
    return n(#mihon, "Mihon repo", "Mihon repos") .. " · " .. komahon
end

function Browse:repoRow()
    local app = self.app
    local sub = Browse.repoSummary(app)
    local checked = app.extensions.lastChecked and app.extensions:lastChecked()
    if checked then
        local age = math.max(0, os.time() - checked)
        sub = sub .. " · checked " .. (age < 3600 and (math.floor(age / 60) .. " min") or (math.floor(age / 3600) .. " h")) .. " ago"
    end
    return { title = "Extension repos", subtitle = sub, icon = "public",
        cb = function() app:open("options", { kind = "repos" }) end }
end

function Browse:install(ext)
    self.status = "Installing " .. ext.name .. "…"
    self:refresh()
    self.app.extensions:install(ext, function(err)
        self.status = nil
        if err then self.app:message("Could not install " .. ext.name .. ":\n" .. tostring(err)) end
        if not self.closed then self:refresh() end
    end)
end
function Browse:uninstall(ext)
    self.app:confirm("Uninstall " .. ext.name .. "?\nLibrary entries from it stay, but cannot update.", "Uninstall", function()
        self.app.extensions:uninstall(ext, function(err)
            if err then self.app:message(tostring(err)) end
            if not self.closed then self:refresh() end
        end)
    end)
end
function Browse:updateAll()
    local app = self.app
    app.extensions:updateAll(function(errors)
        self.status = nil
        if errors and #errors > 0 then app:message("Some updates failed:\n" .. table.concat(errors, "\n")) end
        if not self.closed then self:refresh() end
    end, function(i, n, row)
        self.status = "Updating " .. i .. "/" .. n .. ": " .. tostring(row.name)
        if not self.closed then self:refresh("partial") end
    end)
end
function Browse:extensionInfo(ext)
    local lines = { ext.name, "Language: " .. (LANG[ext.lang] or ext.lang or "?"),
        "Version: " .. tostring(ext.version or "?"), "Type: " .. (ext.origin or "?") }
    if ext.bundled_version and ext.bundled_version ~= ext.version then
        lines[#lines + 1] = "Bundled version: " .. tostring(ext.bundled_version)
    end
    if ext.server_version then
        lines[#lines + 1] = "Server version: " .. tostring(ext.server_version)
            .. (ext.repo_item and ext.repo_item.repo and ("\n  " .. ext.repo_item.repo) or "")
    end
    if ext.description then lines[#lines + 1] = "\n" .. ext.description end
    if ext.broken_reason then lines[#lines + 1] = "\nNote: " .. ext.broken_reason end
    local text = table.concat(lines, "\n")
    if ext.repo_installed and (ext.origin == "builtin" or ext.origin == "catalog") then
        -- A downloaded copy replaces the bundled one; allow going back.
        return self.app:menu(text, {
            { text = "Remove downloaded copy (use bundled version)", callback = function()
                self.app.extensions:removeDownload(ext.id)
                self.app:loadSources()
                if not self.closed then self:refresh() end
            end },
            { text = "Close" },
        })
    end
    self.app:message(text)
end
function Browse:refreshExtensions()
    local app = self.app
    self.status = "Checking extension servers…"
    self:refresh()
    -- Explicit request: bring Wi-Fi up if needed.
    app:online(function()
        app.extensions:checkUpdates(function(err, count, errors)
            self.status = nil
            if err then app:message("Refresh failed: " .. tostring(err))
            elseif errors and #errors > 0 then app:message(table.concat(errors, "\n"))
            elseif count and count > 0 then app:toast(count .. " update(s) available") end
            if not self.closed then self:refresh() end
        end, { force = true })
    end)
end
function Browse:extensionMenu()
    local app = self.app
    app:menu("Extensions", {
        { text = "Check for updates", callback = function() self:refreshExtensions() end },
        { text = "Update all", enabled = app.extensions:updateCount() > 0, callback = function() self:updateAll() end },
        { text = "Extension repos", callback = function() app:open("options", { kind = "repos" }) end },
        { text = "Suwayomi server", callback = function() app:open("options", { kind = "suwayomi" }) end },
        { text = "Languages", callback = function() app:open("options", { kind = "languages" }) end },
        { text = (app:pref("show_nsfw") and "Hide" or "Show") .. " 18+ sources", callback = function()
            app:setPref("show_nsfw", not app:pref("show_nsfw")); self:refresh() end },
    })
end

-- Migrate ----------------------------------------------------------------------
function Browse:migrateRows()
    local app = self.app
    local counts = {}
    for _, entry in pairs(app.library) do
        if entry.favorite then counts[entry.source] = (counts[entry.source] or 0) + 1 end
    end
    local rows = {}
    local ids = {}
    for id in pairs(counts) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        rows[#rows + 1] = { title = app:sourceName(id), right = tostring(counts[id]),
            subtitle = app.sources[id] and "Installed" or "Not installed",
            cb = function() app:open("migrate", { source_id = id }) end }
    end
    self.empty_text = "Add manga to your library first."
    return rows
end

return Browse
