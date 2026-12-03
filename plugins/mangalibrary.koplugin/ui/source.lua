-- Browse one source: Popular / Latest / Search (+ filters) as a cover grid.
-- Long-press a cover to add/remove it from the library directly.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local SourceScreen = Kit.Screen:extend{ name = "mangalibrary_source", swipe_back = false }

function SourceScreen:setup()
    self.page = 1
    self.items = {}
    self.remote_page = 0
    self.has_next = true
    self.mode = self.mode or "popular"
    self.filters = self.filters or {}
    if self.mode == "search" and not self.query then
        self.mode = "popular"
        self.ask_query = true
    end
end

function SourceScreen:onShown()
    if self.ask_query then
        self.ask_query = false
        return self:searchPrompt()
    end
    if self.remote_page == 0 and not self.loading then self:loadMore() end
    self.app.covers:start(self.visible or {})
end

-- Server (Suwayomi) sources describe their filters and sort orders on
-- request; fetch them once, after the first page, so the filter button
-- appears.
function SourceScreen:loadFilters()
    local app, source = self.app, self.source
    if source.filters ~= nil or not source.loadFilters or self.filters_job or source.filters_failed then return end
    self.filters_job = app:job(function(http)
        return source:loadFilters(http)
    end, function(filters)
        self.filters_job = nil
        source.filters = type(filters) == "table" and filters or {}
        if not self.closed and #source.filters > 0 then self:refresh() end
    end, function()
        self.filters_job = nil
        source.filters_failed = true
    end, { timeout = 60 })
end

function SourceScreen:onCoversUpdated()
    if not self.closed then self:refresh() end
end

function SourceScreen:onCloseWidget()
    if self.job and not self.hidden_by_push then self.job:cancel(); self.job = nil; self.loading = false end
    if self.filters_job and not self.hidden_by_push then self.filters_job:cancel(); self.filters_job = nil end
    Kit.Screen.onCloseWidget(self)
end

function SourceScreen:loadMore(advance)
    local app, source = self.app, self.source
    if self.loading or not self.has_next then return end
    self.loading, self.error = true, nil
    self:refresh()
    local page = self.remote_page + 1
    local mode, query, filters = self.mode, self.query, self.filters
    app:online(function()
        self.job = app:job(function(http)
            if mode == "latest" and source.latest then return source:latest(http, page) end
            if mode == "search" or next(filters) then return source:search(http, query or "", page, filters) end
            return source:popular(http, page)
        end, function(result)
            self.loading, self.job = false, nil
            if self.advance_when_loaded then advance, self.advance_when_loaded = true, false end
            result = type(result) == "table" and result or {}
            local seen = {}
            for _, item in ipairs(self.items) do seen[tostring(item.id)] = true end
            local added = 0
            for _, item in ipairs(result.items or {}) do
                if item.id and not seen[tostring(item.id)] then
                    seen[tostring(item.id)] = true
                    self.items[#self.items + 1] = item
                    added = added + 1
                end
            end
            self.remote_page = page
            self.has_next = result.has_next and added > 0
            if self.closed then return end
            -- Jump to the new results only when the user asked for the next
            -- page (not for a background prefetch).
            if advance and page > 1 and self.per_page and added > 0 then
                self.page = math.min(self.page + 1, math.ceil(#self.items / self.per_page))
            end
            self:refresh()
            app.covers:start(self.visible or {})
            self:loadFilters()
        end, function(err)
            self.loading, self.job = false, nil
            self.error = err
            if not self.closed then self:refresh() end
        end, { timeout = 90 })
    end, { declined = function()
        self.loading, self.error = false, "Wi-Fi is off."
        if not self.closed then self:refresh() end
    end })
end

function SourceScreen:title()
    if self.mode == "search" then return '"' .. (self.query or "") .. '"' end
    if self.mode == "latest" then return "Latest" end
    return next(self.filters) and "Filtered" or "Popular"
end

function SourceScreen:build()
    local app, m = self.app, self.m
    local actions = {
        { icon = "search", cb = function() self:searchPrompt() end },
    }
    if self.source.filters and #self.source.filters > 0 then
        actions[#actions + 1] = { icon = "filter", cb = function()
            app:open("options", { kind = "source_filters", source = self.source, filters = self.filters,
                on_apply = function(filters)
                    self.filters = filters
                    self.mode = (self.query and self.query ~= "") and "search" or "popular"
                    self:reset()
                end })
        end }
    end
    actions[#actions + 1] = { icon = "menu", cb = function() self:overflow() end }
    local y = self:topBar{ title = self.source.name, subtitle = self:title(), back = function() app:pop() end,
        actions = actions }
    -- Mode tabs
    local tabs = { { label = "Popular" } }
    if self.source.supports_latest then tabs[#tabs + 1] = { label = "Latest" } end
    if self.mode == "search" then tabs[#tabs + 1] = { label = "Search" } end
    local active = 1
    for i, t in ipairs(tabs) do
        if t.label:lower() == self.mode then active = i end
    end
    y = y + self:tabStrip(tabs, active, y, function(i)
        local mode = tabs[i].label:lower()
        if mode == "search" then return self:searchPrompt() end
        if mode ~= self.mode then self.mode = mode; self.query = nil; self:reset() end
    end, { fill = true })
    local pager_h = m.pager_h
    local area_h = m.h - pager_h - y
    local g = Kit.coverGrid(m.w, area_h, app:pref("library_columns") ~= 0 and app:pref("library_columns") or nil, m.pad, m.gap)
    self.per_page = g.per_page
    local total = math.max(1, math.ceil(#self.items / g.per_page))
    self.total_pages = total
    self.page = math.max(1, math.min(self.page, total))
    local first = (self.page - 1) * g.per_page + 1
    local visible = {}
    for i = first, math.min(#self.items, first + g.per_page - 1) do
        local slot = i - first
        local col, row = slot % g.columns, math.floor(slot / g.columns)
        local item = self.items[i]
        local entry = app:lookup(app.key(self.source.id, item.id))
        local card = { title = item.title, cover_url = item.cover_url, cover_headers = item.cover_headers,
            cover_path = app.covers:path(item.cover_url), dim = entry and entry.favorite, raw = item }
        visible[#visible + 1] = card
        self:coverCard(card, m.pad + col * (g.card_w + m.gap), y + m.pad + row * (g.card_h + m.gap), g, {
            on_tap = function(c) self:openManga(c.raw) end,
            on_hold = function(c) self:quickAdd(c.raw) end,
        })
    end
    self.visible = visible
    if #self.items == 0 then
        if self.loading then self:centerMessage("Loading…", y, area_h)
        elseif self.error then
            self:centerMessage("Could not load:\n" .. self.error, y, area_h, { icon = "error", button = "Retry",
                cb = function() self.has_next = true; self:loadMore(true) end })
        else self:centerMessage("No results.", y, area_h) end
    end
    local label
    if self.loading and #self.items > 0 then label = "Loading more…"
    elseif self.error and #self.items > 0 then label = "Error: tap › to retry"
    else label = string.format("%d / %d%s", self.page, total, self.has_next and "+" or "") end
    local pager_y = m.h - pager_h
    self:pager(self.page, self.has_next and total + 1 or total, pager_y, function(p) self:goPage(p) end, label,
        { no_last = self.has_next })
end

function SourceScreen:goPage(p)
    if p < 1 then return end
    if p > (self.total_pages or 1) then
        if self.has_next or self.error then
            self.has_next = true
            if self.loading then self.advance_when_loaded = true else self:loadMore(true) end
        end
        return
    end
    if p == self.page then return end
    self.page = p
    self:refresh("partial")
    self.app.covers:start(self.visible or {})
    -- Prefetch the next remote page when reaching the last local page.
    if p == self.total_pages and self.has_next and not self.loading and not self.error then self:loadMore() end
end

function SourceScreen:reset()
    if self.job then self.job:cancel(); self.job = nil end
    self.items, self.page, self.remote_page, self.has_next, self.loading, self.error = {}, 1, 0, true, false, nil
    self:loadMore()
end

function SourceScreen:searchPrompt()
    self.app:input("Search " .. self.source.name, self.query or "", function(text)
        text = text:match("^%s*(.-)%s*$")
        if text == "" then self.mode, self.query = "popular", nil
        else self.mode, self.query = "search", text end
        self:reset()
    end, { hint = "Title" })
end

function SourceScreen:openManga(item)
    local app = self.app
    local entry = app:entry(self.source.id, item)
    app:open("manga", { entry = entry })
end

function SourceScreen:quickAdd(item)
    local app = self.app
    local entry = app:entry(self.source.id, item)
    app:setFavorite(entry, not entry.favorite)
    app:toast(entry.favorite and ("Added to library: " .. (item.title or "")) or "Removed from library")
    self:refresh()
end

function SourceScreen:overflow()
    local app = self.app
    app:menu(self.source.name, {
        { text = "Reload", callback = function() self:reset() end },
        { text = "Source: " .. (self.source.base_url or self.source.id), enabled = false },
    })
end

return SourceScreen
