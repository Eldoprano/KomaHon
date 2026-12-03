-- Global search: query every enabled source (a few at a time), show each
-- source's first results as a row of covers. Also used by Migrate, where
-- tapping a result picks the migration target.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Global = Kit.Screen:extend{ name = "mangalibrary_globalsearch", swipe_back = false }
Global.CONCURRENCY = 2 -- forks are cheap, but e-readers have little RAM

function Global:setup()
    self.page = 1
    self.results = {}
    self.order = {}
    local Browse = dofile(HERE .. "browse.lua")
    local langs = self.app:pref("browse_langs") or {}
    self.hidden_nsfw = {} -- 18+ sources left out (see showHidden)
    for _, source in ipairs(self.app:sourceList()) do
        local lang_ok = next(langs) == nil or langs[source.lang or "en"]
        if self.only_sources then lang_ok = self.only_sources[source.id] and true or false end
        if (lang_ok or self.all_langs) and source.id ~= self.exclude_source then
            if self.only_sources or self.app:pref("show_nsfw") or not source.nsfw then
                self.order[#self.order + 1] = source
                self.results[source.id] = { state = "waiting" }
            else
                self.hidden_nsfw[#self.hidden_nsfw + 1] = source
            end
        end
    end
    self.Browse = Browse
    self.jobs = {}
    -- Opening the screen is one visit of the "N more hidden (18+)" hint.
    self.show_nsfw_hint = #self.hidden_nsfw > 0 and Browse.nsfwHintAllowed(self.app, self, "globalsearch")
end

-- "Show" on the 18+ hint: turn 18+ sources on (same as the menu toggle) and
-- search the ones left out too; results so far stay.
function Global:showHidden()
    self.app:setPref("show_nsfw", true)
    for _, source in ipairs(self.hidden_nsfw or {}) do
        if not self.results[source.id] then
            self.order[#self.order + 1] = source
            self.results[source.id] = { state = "waiting" }
        end
    end
    self.hidden_nsfw, self.show_nsfw_hint = {}, false
    if not self.closed then self:refresh() end
    if self.started then self:pump() end
end

function Global:onShown()
    if not self.started then
        self.started = true
        self.app:online(function() self:pump() end)
    end
    self.app.covers:start(self.visible or {})
end

function Global:pump()
    if self.closed and not self.hidden_by_push then return end
    local running = 0
    for _, r in pairs(self.results) do if r.state == "loading" then running = running + 1 end end
    for _, source in ipairs(self.order) do
        if running >= Global.CONCURRENCY then break end
        local r = self.results[source.id]
        if r.state == "waiting" then
            r.state = "loading"
            running = running + 1
            local query = self.query
            self.jobs[source.id] = self.app:job(function(http)
                return source:search(http, query, 1, {})
            end, function(result)
                r.state = "done"
                r.items = type(result) == "table" and result.items or {}
                self:changed()
            end, function(err)
                r.state, r.error = "error", err
                self:changed()
            end, { timeout = 60 })
        end
    end
end

function Global:changed()
    if not self.closed then
        self:refresh()
        self.app.covers:start(self.visible or {})
    end
    self:pump()
end

function Global:onCloseWidget()
    if not self.hidden_by_push then
        for _, job in pairs(self.jobs) do job:cancel() end
    end
    Kit.Screen.onCloseWidget(self)
end

function Global:build()
    local app, m = self.app, self.m
    local done = 0
    for _, r in pairs(self.results) do if r.state == "done" or r.state == "error" then done = done + 1 end end
    local y = self:topBar{ title = (self.migrate_from and "Migrate: " or "") .. '"' .. self.query .. '"',
        subtitle = string.format("%d / %d sources%s", done, #self.order, self.only_results and " · with results" or ""),
        back = function() app:pop() end,
        actions = {
            { icon = "search", cb = function()
                app:input("Search", self.query, function(t)
                    t = t:match("^%s*(.-)%s*$")
                    if t ~= "" then
                        app:replace(Global:new{ app = app, query = t, migrate_from = self.migrate_from,
                            on_pick = self.on_pick, exclude_source = self.exclude_source,
                            only_sources = self.only_sources })
                    end
                end)
            end },
            { icon = "filter", cb = function() self.only_results = not self.only_results; self.page = 1; self:refresh() end },
        } }
    local pager_h = m.pager_h
    local bottom = m.h - pager_h
    local cover_w = math.floor((m.w - 2 * m.pad - 3 * m.gap) / 4)
    local cover_h = math.floor(cover_w * 1.45)
    local section_h = S(34) + cover_h + S(40)
    local compact_h = S(44)
    -- Sections with results first (Mihon's order), then the rest.
    local rows = {}
    for _, source in ipairs(self.order) do
        local r = self.results[source.id]
        if r.state == "done" and r.items and #r.items > 0 then rows[#rows + 1] = { source = source, r = r, h = section_h } end
    end
    if not self.only_results then
        for _, source in ipairs(self.order) do
            local r = self.results[source.id]
            if not (r.state == "done" and r.items and #r.items > 0) then rows[#rows + 1] = { source = source, r = r, h = compact_h } end
        end
    end
    if self.show_nsfw_hint and not app:pref("show_nsfw") and #self.hidden_nsfw > 0 then
        rows[#rows + 1] = { hint = #self.hidden_nsfw, h = compact_h }
    end
    local pages, cur, used = {}, {}, 0
    for _, row in ipairs(rows) do
        if used + row.h > bottom - y and #cur > 0 then pages[#pages + 1] = cur; cur, used = {}, 0 end
        cur[#cur + 1] = row; used = used + row.h
    end
    if #cur > 0 then pages[#pages + 1] = cur end
    self.total_pages = math.max(1, #pages)
    self.page = math.max(1, math.min(self.page, self.total_pages))
    if #self.order == 0 then self:centerMessage("No sources enabled.", y, bottom - y) end
    local ry = y
    local visible = {}
    for _, row in ipairs(pages[self.page] or {}) do
        local source, r = row.source, row.r
        local lang = source and (self.Browse.LANG[source.lang] or source.lang or "")
        if row.hint then
            local bw = math.max(S(84), self:measure("Show", 14, true) + S(24))
            self:text(row.hint .. " more hidden (18+)", m.pad, ry + S(4), m.w - 3 * m.pad - bw, { size = 14, bold = true })
            self:text("18+ sources were not searched", m.pad, ry + S(24), m.w - 3 * m.pad - bw, { size = 11, color = Kit.DARK })
            self:button("Show", m.w - m.pad - bw, ry + S(6), bw, compact_h - S(12), function() self:showHidden() end)
        elseif row.h == compact_h then
            local state = r.state == "loading" and "Searching…" or r.state == "waiting" and "Waiting" or
                r.state == "error" and ("Error: " .. tostring(r.error)) or "No results"
            self:text(source.name, m.pad, ry + S(4), m.w * 0.5, { size = 14, bold = true })
            self:text(lang, m.pad, ry + S(24), m.w * 0.5, { size = 11, color = Kit.DARK })
            self:text(state, m.w * 0.5, ry, m.w * 0.5 - m.pad, { size = 12, color = Kit.DARK, align = "right", h = compact_h })
        else
            self:text(source.name .. "  ·  " .. lang, m.pad, ry + S(6), m.w - 2 * m.pad - S(30), { size = 14, bold = true })
            self:text("›", m.w - m.pad - S(20), ry, S(20), { size = 20, bold = true, h = S(34) })
            self:hit(0, ry, m.w, S(34), function()
                app:open("source", { source = source, mode = "search", query = self.query })
            end)
            local g = { card_w = cover_w, cover_h = cover_h, card_h = cover_h + S(38) }
            for i = 1, math.min(4, #r.items) do
                local item = r.items[i]
                local entry = app:lookup(app.key(source.id, item.id))
                local card = { title = item.title, cover_url = item.cover_url, cover_headers = item.cover_headers,
                    cover_path = app.covers:path(item.cover_url), dim = entry and entry.favorite, raw = item }
                visible[#visible + 1] = card
                self:coverCard(card, m.pad + (i - 1) * (cover_w + m.gap), ry + S(34), g, {
                    on_tap = function(c) self:pick(source, c.raw) end,
                })
            end
        end
        self:rect(m.pad, ry + row.h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
        ry = ry + row.h
    end
    self.visible = visible
    self:pager(self.page, self.total_pages, bottom, function(p) self:goPage(p) end)
end

function Global:pick(source, item)
    local app = self.app
    if self.on_pick then return self.on_pick(source, item) end
    app:open("manga", { entry = app:entry(source.id, item) })
end

function Global:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
    self.app.covers:start(self.visible or {})
end
function Global:onCoversUpdated() self:refresh() end

return Global
