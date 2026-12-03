-- Tracking sheet for one manga (Mihon's Tracking dialog): bind to AniList /
-- MyAnimeList / Kitsu / MangaUpdates, edit status, chapters, score, dates.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Tracking = Kit.Screen:extend{ name = "mangalibrary_tracking", swipe_back = true }

function Tracking:setup()
    self.page = 1
    local ok, Trackers = pcall(dofile, self.app.HERE .. "trackers/init.lua")
    self.Trackers = ok and type(Trackers) == "table" and Trackers or nil
    self.load_error = not ok and tostring(Trackers) or nil
end

function Tracking:creds(id)
    local all = self._creds or self.app.settings:readSetting("trackers") or {}
    return all[id]
end

function Tracking:build()
    local app, m, entry = self.app, self.m, self.entry
    local y = self:topBar{ title = "Tracking", subtitle = entry.manga.title, subtitle_bold = false,
        back = function() app:pop() end }
    if not self.Trackers then
        return self:centerMessage("Tracking is unavailable:\n" .. tostring(self.load_error), y, m.h - y)
    end
    entry.trackers = entry.trackers or {}
    local block_h = S(132)
    for _, t in ipairs(self.Trackers.list()) do
        if y + block_h > m.h then break end
        local creds = self:creds(t.id)
        local bound = entry.trackers[t.id]
        self:text(t.name, m.pad, y + S(8), m.w * 0.6, { size = 16, bold = true })
        if not self.Trackers.isLoggedIn(t.id, creds) then
            self:text("Not logged in", m.pad, y + S(36), m.w * 0.6, { size = 13, color = Kit.DARK })
            self:button("Log in", m.w - m.pad - S(120), y + S(10), S(120), S(40), function()
                app:open("tracker_login", { tracker = t, on_done = function() self:refresh() end })
            end)
            y = y + S(70)
        elseif not bound then
            self:text("Not tracked", m.pad, y + S(36), m.w * 0.6, { size = 13, color = Kit.DARK })
            self:button("Add", m.w - m.pad - S(120), y + S(10), S(120), S(40), function() self:bind(t) end, "filled")
            y = y + S(70)
        else
            self:text(bound.title or tostring(bound.remote_id), m.pad, y + S(32), m.w - 2 * m.pad - S(50), { size = 13, color = Kit.DARK })
            self:icon("menu", m.w - m.pad - S(28), y + S(8), S(28))
            self:hit(m.w - S(60), y, S(60), S(56), function() self:trackerMenu(t, bound) end)
            local cw = math.floor((m.w - 2 * m.pad) / 3)
            local cy = y + S(60)
            local status_label = bound.status or "–"
            for _, st in ipairs(t.statuses or {}) do if st.key == bound.status then status_label = st.label end end
            local cells = {
                { "Status", status_label, function() self:editStatus(t, bound) end },
                { "Chapters", tostring(bound.progress or 0) .. "/" .. tostring(bound.total_chapters or "?"), function() self:editProgress(t, bound) end },
                { "Score", bound.score and bound.score ~= 0 and tostring(bound.score) or "–", function() self:editScore(t, bound) end },
            }
            for i, c in ipairs(cells) do
                local cx = m.pad + (i - 1) * cw
                self:border(cx + S(2), cy, cw - S(4), S(58), 1, Kit.GRAY, S(6))
                self:text(c[1], cx, cy + S(6), cw, { size = 11, color = Kit.DARK, align = "center" })
                self:text(c[2], cx + S(6), cy + S(26), cw - S(12), { size = 15, bold = true, align = "center" })
                self:hit(cx, cy, cw, S(58), c[3])
            end
            y = y + block_h
        end
        self:rect(m.pad, y - S(4), m.w - 2 * m.pad, 1, Kit.LIGHT)
    end
    if self.status then self:text(self.status, m.pad, m.h - S(40), m.w - 2 * m.pad, { size = 13, color = Kit.DARK }) end
end

function Tracking:run(fn, done)
    local app = self.app
    self.status = "Working…"; self:refresh()
    local all = app.settings:readSetting("trackers") or {}
    self._creds = all
    app:online(function()
        app:job(function(http)
            -- Tokens may be refreshed in the child; send them back.
            local value = fn(http)
            return { value = value, creds = all }
        end, function(r)
            self.status = nil
            if type(r) == "table" and type(r.creds) == "table" then
                app.settings:saveSetting("trackers", r.creds); app:saveSettings()
            end
            local result = type(r) == "table" and r.value or nil
            if done then done(result) end
            if not self.closed then self:refresh() end
        end, function(err)
            self.status = nil
            app:message("Tracker error:\n" .. tostring(err))
            if not self.closed then self:refresh() end
        end, { timeout = 60 })
    end, { declined = function()
        self.status = nil
        if not self.closed then self:refresh() end
    end })
end

function Tracking:save(t, state)
    local entry = self.entry
    entry.trackers = entry.trackers or {}
    local cur = entry.trackers[t.id] or {}
    for k, v in pairs(state or {}) do cur[k] = v end
    entry.trackers[t.id] = cur
    self.app:save(self.entry)
end

function Tracking:bind(t)
    local app, entry = self.app, self.entry
    app:input("Search " .. t.name, entry.manga.title or "", function(query)
        local creds = self:creds(t.id)
        -- Nothing for the title as typed: simpler forms and the manga's
        -- other titles are tried, and the list says which one matched.
        local Trackers = self.Trackers
        local others = Trackers.otherTitles(entry, t.id)
        self:run(function(http)
            local results, form = Trackers.search(http, t.id, creds, query, others)
            return { results = results, form = form }
        end, function(found)
            local results = type(found) == "table" and found.results
            if type(results) ~= "table" or #results == 0 then return app:message("No results on " .. t.name) end
            local form = found.form
            local simpler = form and form:lower() ~= (query:match("^%s*(.-)%s*$") or ""):lower()
            local items = {}
            for _, r in ipairs(results) do
                local meta = {}
                if r.format then meta[#meta + 1] = r.format end
                if r.start_year then meta[#meta + 1] = tostring(r.start_year) end
                if r.total_chapters then meta[#meta + 1] = r.total_chapters .. " ch." end
                if r.publishing_status then meta[#meta + 1] = r.publishing_status end
                items[#items + 1] = { text = r.title .. (#meta > 0 and ("  (" .. table.concat(meta, ", ") .. ")") or ""),
                    callback = function() self:confirmBind(t, r) end }
            end
            app:menu(simpler and ('Nothing for "' .. query .. '". Results for "' .. form .. '":')
                or "Choose the matching entry", items)
        end)
    end)
end

function Tracking:confirmBind(t, r)
    local app, entry = self.app, self.entry
    local creds = self:creds(t.id)
    local read = 0
    for _, c in ipairs(entry.chapters or {}) do
        if entry.read and entry.read[tostring(c.id)] and tonumber(c.number) then read = math.max(read, math.floor(tonumber(c.number))) end
    end
    self:run(function(http)
        local current = t.get(http, creds, r.remote_id)
        if current then return { state = current, existed = true } end
        local changes = { status = read > 0 and "reading" or "plan_to_read" }
        if read > 0 then changes.progress = read end
        return { state = t.update(http, creds, r.remote_id, changes), existed = false }
    end, function(result)
        local state = result.state or {}
        state.remote_id, state.title, state.url = r.remote_id, r.title, r.url
        state.total_chapters = state.total_chapters or r.total_chapters
        self:save(t, state)
        -- Mihon: if the tracker is behind local progress, offer to push it.
        if result.existed and read > (tonumber(state.progress) or 0) then
            app:confirm(string.format("%s has %d chapters read; you read up to %d here. Update %s?", t.name,
                tonumber(state.progress) or 0, read, t.name), "Update", function()
                self:update(t, { progress = read })
            end)
        end
    end)
end

function Tracking:update(t, changes)
    local bound = self.entry.trackers[t.id]
    local creds = self:creds(t.id)
    self:run(function(http) return t.update(http, creds, bound.remote_id, changes) end, function(state)
        self:save(t, type(state) == "table" and state or changes)
    end)
end

function Tracking:editStatus(t, bound)
    local items = {}
    for _, st in ipairs(t.statuses or {}) do
        items[#items + 1] = { text = (st.key == bound.status and "● " or "  ") .. st.label,
            callback = function() self:update(t, { status = st.key }) end }
    end
    self.app:menu("Status", items)
end

function Tracking:editProgress(t, bound)
    self.app:input("Chapters read" .. (bound.total_chapters and (" (of " .. bound.total_chapters .. ")") or ""),
        tostring(bound.progress or 0), function(text)
            local n = tonumber(text)
            if not n or n < 0 then return end
            self:update(t, { progress = math.floor(n) })
        end, { number = true })
end

function Tracking:editScore(t, bound)
    local fmt = t.score_format or { min = 0, max = 10, step = 1 }
    if type(fmt) == "function" then fmt = fmt(self:creds(t.id)) end
    local items = {}
    local max, step = fmt.max or 10, fmt.step or 1
    if (max - (fmt.min or 0)) / step <= 12 then
        for v = max, fmt.min or 0, -step do
            items[#items + 1] = { text = v == 0 and "No score" or tostring(v), callback = function() self:update(t, { score = v }) end }
        end
        self.app:menu("Score", items)
    else
        self.app:input(string.format("Score (%s–%s)", tostring(fmt.min or 0), tostring(max)), tostring(bound.score or 0), function(text)
            local v = tonumber(text)
            if v and v >= (fmt.min or 0) and v <= max then self:update(t, { score = v }) end
        end, { number = true })
    end
end

function Tracking:trackerMenu(t, bound)
    local app = self.app
    app:menu(t.name, {
        { text = "Open on " .. t.name .. ": " .. tostring(bound.url or bound.remote_id), enabled = false },
        { text = "Refresh from " .. t.name, callback = function()
            self:run(function(http) return t.get(http, self:creds(t.id), bound.remote_id) end, function(state)
                if state then self:save(t, state) end
            end)
        end },
        { text = "Stop tracking here", callback = function()
            self.entry.trackers[t.id] = nil; app:save(self.entry); self:refresh()
        end },
        { text = "Remove from " .. t.name .. " list", enabled = t.remove ~= nil, callback = function()
            app:confirm("Remove this entry from your " .. t.name .. " list?", "Remove", function()
                self:run(function(http) return t.remove(http, self:creds(t.id), bound.remote_id) end, function()
                    self.entry.trackers[t.id] = nil; app:save(self.entry)
                end)
            end)
        end },
    })
end

return Tracking
