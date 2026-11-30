-- Categories: edit (add/rename/reorder/delete) or assign manga to categories.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Categories = Kit.Screen:extend{ name = "mangalibrary_categories", swipe_back = true }

function Categories:setup()
    self.page = 1
    if self.assign then
        -- true: every selected manga has it; false: none has it;
        -- "some": only some have it. "some" is left as it is on OK, so
        -- adding a category to several manga does not take away the ones
        -- only a few of them were in.
        self.checked = {}
        for _, name in ipairs(self.app.categories) do
            local with = 0
            for _, entry in ipairs(self.assign) do
                for _, c in ipairs(entry.categories or {}) do
                    if c == name then with = with + 1; break end
                end
            end
            self.checked[name] = (with == #self.assign and #self.assign > 0) and true or (with > 0 and "some" or false)
        end
    end
end

function Categories:build()
    local app, m = self.app, self.m
    local assigning = self.assign ~= nil
    local y = self:topBar{ title = assigning and "Set categories" or "Edit categories",
        subtitle = assigning and (#self.assign == 1 and self.assign[1].manga.title or (#self.assign .. " manga")) or nil,
        back = function() app:pop() end,
        actions = { { icon = "add", cb = function() self:create() end } } }
    local footer_h = assigning and S(60) or 0
    local pager_h = m.pager_h
    local bottom = m.h - footer_h - pager_h
    local row_h = S(56)
    local per = math.max(1, math.floor((bottom - y) / row_h))
    local cats = app.categories
    self.total_pages = math.max(1, math.ceil(#cats / per))
    self.page = math.max(1, math.min(self.page, self.total_pages))
    if #cats == 0 then
        self:centerMessage("No categories yet.\nTap + to create one.", y, bottom - y, { icon = "label" })
    end
    local first = (self.page - 1) * per + 1
    for i = first, math.min(#cats, first + per - 1) do
        local name = cats[i]
        local ry = y + (i - first) * row_h
        if assigning then
            local state = self.checked[name]
            self:icon(state == true and "checkbox" or (state == "some" and "checkbox_excluded" or "checkbox_blank"), m.pad, ry + math.floor((row_h - S(26)) / 2), S(26))
            self:text(name, m.pad * 2 + S(26), ry, m.w - 3 * m.pad - S(26), { size = 16, h = row_h })
            self:hit(0, ry, m.w, row_h, function()
                -- some -> all -> none
                self.checked[name] = self.checked[name] ~= true
                self:refresh()
            end)
        else
            self:icon("label", m.pad, ry + math.floor((row_h - S(24)) / 2), S(24))
            local count = #app:favorites(name)
            self:text(name, m.pad * 2 + S(24), ry, m.w - S(220), { size = 16, h = row_h })
            self:text(count .. " manga", m.w - m.pad - S(200), ry, S(80), { size = 12, h = row_h, color = Kit.DARK, align = "right" })
            -- reorder arrows + edit
            local ax = m.w - m.pad - S(100)
            if i > 1 then
                self:icon("arrow_up", ax, ry + S(14), S(26))
                self:hit(ax - S(6), ry, S(38), row_h, function() self:move(i, -1) end)
            end
            if i < #cats then
                self:icon("arrow_down", ax + S(36), ry + S(14), S(26))
                self:hit(ax + S(30), ry, S(38), row_h, function() self:move(i, 1) end)
            end
            self:icon("edit", ax + S(72), ry + S(14), S(26))
            self:hit(ax + S(66), ry, S(40), row_h, function() self:edit(i) end)
            self:hit(0, ry, ax - S(10), row_h, function() self:edit(i) end)
        end
        self:rect(m.pad, ry + row_h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
    end
    self:pager(self.page, self.total_pages, bottom, function(p) self:goPage(p) end)
    if assigning then
        local bw = math.floor((m.w - 3 * m.pad) / 2)
        self:button("Cancel", m.pad, m.h - footer_h + S(9), bw, footer_h - S(18), function() app:pop() end, "outline")
        self:button("OK", 2 * m.pad + bw, m.h - footer_h + S(9), bw, footer_h - S(18), function() self:apply() end, "filled")
    end
end

function Categories:apply()
    for _, entry in ipairs(self.assign) do
        local had = {}
        for _, c in ipairs(entry.categories or {}) do had[c] = true end
        local list = {}
        for _, name in ipairs(self.app.categories) do
            local state = self.checked[name]
            if state == true or (state == "some" and had[name]) then list[#list + 1] = name end
        end
        entry.categories = list
        if not entry.favorite then self.app:setFavorite(entry, true) else self.app:save(entry) end
    end
    if self.on_done then self.on_done() end
    self.app:pop()
end

function Categories:create()
    local app = self.app
    app:input("New category", "", function(value)
        local name = value:match("^%s*(.-)%s*$")
        if name == "" or #name > 48 then return app:message("Use a name up to 48 characters.") end
        for _, c in ipairs(app.categories) do
            if c:lower() == name:lower() then return app:message("That category already exists.") end
        end
        app.categories[#app.categories + 1] = name
        if self.checked then self.checked[name] = true end
        app:saveSettings()
        self:refresh()
    end)
end

function Categories:move(i, d)
    local cats = self.app.categories
    cats[i], cats[i + d] = cats[i + d], cats[i]
    self.app:saveSettings()
    self:refresh()
end

function Categories:edit(i)
    local app = self.app
    local old = app.categories[i]
    app:menu(old, {
        { text = "Rename", callback = function()
            app:input("Rename category", old, function(value)
                local name = value:match("^%s*(.-)%s*$")
                if name == "" then return end
                app.categories[i] = name
                for _, entry in pairs(app.library) do
                    for j, c in ipairs(entry.categories or {}) do if c == old then entry.categories[j] = name end end
                end
                app:save(); self:refresh()
            end)
        end },
        { text = "Delete", callback = function()
            app:confirm("Delete category \"" .. old .. "\"? Its manga stay in the library.", "Delete", function()
                table.remove(app.categories, i)
                for _, entry in pairs(app.library) do
                    for j = #(entry.categories or {}), 1, -1 do
                        if entry.categories[j] == old then table.remove(entry.categories, j) end
                    end
                end
                app:save(); self:refresh()
            end)
        end },
    })
end

function Categories:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
end

return Categories
