-- Migration (Mihon's Browse → Migrate): move a library manga to another
-- source, carrying read state (matched by chapter number), categories,
-- trackers and history.
-- Opened with { entry = } (one manga: straight to the search), { source_id = }
-- (the library manga of one source) or { gone = true } (every library manga
-- whose source is no longer available, to go through them one by one).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Migrate = Kit.Screen:extend{ name = "mangalibrary_migrate", swipe_back = true }

function Migrate:setup() self.page = 1 end

-- "Install source": install the server's extension for a gone source, then
-- either the manga work again (back to this list) or it is picked anew.
function Migrate:getSource(entry)
    local app = self.app
    local function finish(after)
        self.status = nil
        if not self.closed then after() end
    end
    -- (Offline, KOReader asks for Wi-Fi first: nothing to show yet.)
    if app:isOnline() then
        self.status = "Installing…"
        self:refresh()
    end
    app:offerGetSource(entry, function() finish(function() self:refresh() end) end,
        function() finish(function() self:search(entry) end) end, function() finish(function() self:refresh() end) end)
end

function Migrate:onShown()
    -- Which sources the server can give back needs its whole extension
    -- list: read it now when online and not known yet.
    if self.gone and not self.list_asked and self.app.extensions then
        self.list_asked = true
        self.app.extensions:ensureList(function(_, loaded)
            if loaded and not self.closed then self:refresh() end
        end)
    end
    -- Single manga: go straight to the search for a target.
    if self.entry and not self.searched then
        self.searched = true
        self:search(self.entry)
    end
end

function Migrate:build()
    local app, m = self.app, self.m
    local list, twins = {}, {}
    if self.gone then
        list, twins = app:goneEntries()
    elseif self.source_id then
        for _, entry in ipairs(app:favorites()) do
            if entry.source == self.source_id then list[#list + 1] = entry end
        end
        table.sort(list, function(a, b) return (a.manga.title or "") < (b.manga.title or "") end)
    elseif self.entry then list = { self.entry } end
    local subtitle = self.source_id and app:sourceName(self.source_id) or nil
    if self.gone then subtitle = #list .. " manga from sources no longer available" end
    local y = self:topBar{ title = "Migrate", subtitle = self.status or subtitle, back = function() app:pop() end }
    if self.gone then
        if #list == 0 then
            return self:centerMessage("Every manga in your library has a source.", y, m.h - y)
        end
        -- What to do, once, above the list.
        local hh = S(62)
        self:textbox("Tap a manga to search for it in your sources. If its source is missing, install the "
            .. "Mihon extension first (Browse → Extensions), or tap Install source where the server has it.", m.pad, y + S(6), m.w - 2 * m.pad, hh,
            { size = 12, color = Kit.DARK, line_height = 0.1 })
        y = y + hh + S(6)
        self:rect(0, y - 1, m.w, 1, Kit.LIGHT)
    end
    local bottom = m.h - m.pager_h
    local row_h = S(64)
    -- Per source, once for the whole list.
    local cache = {}
    local function providers(source_id, entry)
        if cache[source_id] == nil then cache[source_id] = app:sourceFix(source_id, entry) or false end
        return cache[source_id] or nil
    end
    local per = math.max(1, math.floor((bottom - y) / row_h))
    self.total_pages = math.max(1, math.ceil(#list / per))
    self.page = math.max(1, math.min(self.page, self.total_pages))
    local first = (self.page - 1) * per + 1
    for i = first, math.min(#list, first + per - 1) do
        local entry = list[i]
        local ry = y + (i - first) * row_h
        -- A source the server has an extension for: one tap gets it.
        local provider = self.gone and providers(entry.source, entry)
        local bw = provider and S(104) or 0
        local right = provider and (bw + m.pad) or S(40)
        self:text(entry.manga.title or "", m.pad, ry + S(8), m.w - 2 * m.pad - right, { size = 15, bold = true })
        local copies = twins[entry] and (" · " .. (#twins[entry] + 1) .. " copies in library") or ""
        self:text((self.gone and (app:sourceName(entry.source, true) .. " · ") or "") .. app:readCount(entry)
            .. " read · " .. #(entry.chapters or {}) .. " chapters" .. copies, m.pad, ry + S(34),
            m.w - 2 * m.pad - (provider and right or 0), { size = 12, color = Kit.DARK })
        if provider then
            self:button("Install source", m.w - m.pad - bw, ry + S(10), bw, row_h - S(20), function() self:getSource(entry) end, "filled")
        else
            self:icon("swap", m.w - m.pad - S(28), ry + S(18), S(28))
        end
        self:rect(m.pad, ry + row_h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
        self:hit(0, ry, m.w - (provider and right or 0), row_h, function() self:search(entry) end)
    end
    self:pager(self.page, self.total_pages, bottom, function(p)
        if p >= 1 and p <= self.total_pages then self.page = p; self:refresh() end
    end)
end

-- First the sources to search (remembered), then the search.
function Migrate:search(entry)
    local app = self.app
    app:open("migrate_sources", { entry = entry, on_search = function(ids)
        app:open("globalsearch", { query = entry.manga.title or "", migrate_from = entry, exclude_source = entry.source,
            only_sources = ids, on_pick = function(source, item) self:confirm(entry, source, item) end })
    end })
end

function Migrate:confirm(old, source, item)
    local app = self.app
    app:menu("Migrate to " .. source.name .. "?\n" .. (item.title or ""), {
        { text = "Migrate (remove old entry from library)", callback = function() self:run(old, source, item, true) end },
        { text = "Copy (keep both)", callback = function() self:run(old, source, item, false) end },
    })
end

function Migrate:run(old, source, item, remove_old)
    local app = self.app
    local new = app:entry(source.id, item)
    app:toast("Fetching chapters from " .. source.name .. "…")
    app:refreshManga(new, function(err, entry)
        if err then return app:message("Migration failed:\n" .. tostring(err)) end
        -- Map read state by chapter number. A manga of a removed source can
        -- be in the library twice: what was read in either copy counts.
        local olds = { old, unpack(app:goneTwins(old)) }
        local read_numbers = {}
        for _, from in ipairs(olds) do
            for _, c in ipairs(from.chapters or {}) do
                if from.read and from.read[tostring(c.id)] and tonumber(c.number) then read_numbers[tonumber(c.number)] = true end
            end
        end
        local ids = {}
        for _, c in ipairs(entry.chapters or {}) do
            if tonumber(c.number) and read_numbers[tonumber(c.number)] then ids[#ids + 1] = tostring(c.id) end
        end
        entry.read = entry.read or {}
        for _, id in ipairs(ids) do entry.read[id] = true end
        entry.categories = old.categories
        entry.trackers = old.trackers
        entry.viewer = old.viewer
        entry.keep_updated = old.keep_updated
        entry.fetched = entry.fetched or {}
        for _, c in ipairs(entry.chapters or {}) do entry.fetched[tostring(c.id)] = 0 end
        app:setFavorite(entry, true)
        if remove_old then
            for _, from in ipairs(olds) do app:setFavorite(from, false) end
        end
        app:save()
        -- Back to where the migration began (the list, or what the manga page
        -- was opened from), never the old manga; the new manga opens.
        local base
        for i, screen in ipairs(app.stack) do if screen == self then base = i end end
        if base then
            if self.entry then
                base = base - 1
                local before = app.stack[base]
                if before and before.name == "mangalibrary_manga" and before.key == app:entryKey(old) then base = base - 1 end
            end
            app:unwind(math.max(1, base))
        end
        app:open("manga", { entry = entry })
        app:toast("Migrated · " .. #ids .. " read chapter(s) carried over")
    end)
end

return Migrate
