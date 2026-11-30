-- History tab: recently read manga with resume and remove.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local History = Kit.Screen:extend{ name = "mangalibrary_history", keep_on_push = true }

function History:setup() self.page = 1 end

function History:build()
    local app, m = self.app, self.m
    local y = self:topBar{ title = self.query and ('History: "' .. self.query .. '"') or "History",
        subtitle = app:pref("incognito") and "Incognito mode is on" or nil,
        back = self.query and function() self.query = nil; self:refresh() end or nil,
        actions = {
            { icon = "search", cb = function()
                app:input("Search history", self.query or "", function(t)
                    t = t:match("^%s*(.-)%s*$"); self.query = t ~= "" and t or nil; self.page = 1; self:refresh()
                end)
            end },
            { icon = "delete", cb = function()
                app:confirm("Clear all reading history?", "Clear", function()
                    for _, e in pairs(app.library) do e.history = nil end
                    app:save(); self:refresh()
                end)
            end },
        } }
    local rows = {}
    for _, row in ipairs(app:historyFeed()) do
        if not self.query or (row.entry.manga.title or ""):lower():find(self.query:lower(), 1, true) then
            rows[#rows + 1] = row
        end
    end
    local nav_y = m.h - m.nav_h
    local pager_h = m.pager_h
    local bottom = nav_y - pager_h
    local row_h = S(86)
    local per = math.max(1, math.floor((bottom - y) / row_h))
    self.total_pages = math.max(1, math.ceil(#rows / per))
    self.page = math.max(1, math.min(self.page, self.total_pages))
    if #rows == 0 then
        self:centerMessage("Nothing read recently.", y, bottom - y, { icon = "history" })
    end
    local visible = {}
    local first = (self.page - 1) * per + 1
    for i = first, math.min(#rows, first + per - 1) do
        local row = rows[i]
        local entry = row.entry
        local ry = y + (i - first) * row_h
        local thumb_w = math.floor((row_h - S(12)) / 1.45)
        local item = app:coverItem(entry)
        visible[#visible + 1] = item
        self:rect(m.pad, ry + S(6), thumb_w, row_h - S(12), Kit.FAINT)
        self:image(app:coverPath(entry), m.pad, ry + S(6), thumb_w, row_h - S(12))
        local x = m.pad * 2 + thumb_w
        local tw = m.w - x - S(96)
        self:text(entry.manga.title or "", x, ry + S(12), tw, { size = 15, bold = true })
        local chapter = row.chapter
        local sub = (chapter and chapter.title or "Chapter") .. " · " .. os.date("%d %b %H:%M", row.time)
        if entry.history.page then sub = sub .. " · p." .. entry.history.page end
        self:text(sub, x, ry + S(40), tw, { size = 12, color = Kit.DARK })
        -- Remove and resume buttons
        local bx = m.w - m.pad - S(36)
        self:icon("play", bx, ry + math.floor((row_h - S(32)) / 2), S(32))
        self:hit(bx - S(8), ry, S(48), row_h, function() self:resume(row) end)
        self:icon("delete", bx - S(46), ry + math.floor((row_h - S(26)) / 2), S(26))
        self:hit(bx - S(56), ry, S(46), row_h, function()
            entry.history = nil; app:save(entry); self:refresh()
        end)
        self:rect(x, ry + row_h - 1, m.w - x, 1, Kit.LIGHT)
        self:hit(0, ry, bx - S(60), row_h, function() app:open("manga", { entry = entry }) end)
    end
    self.visible = visible
    self:pager(self.page, self.total_pages, bottom, function(p) self:goPage(p) end)
    self:bottomNav("history", function(id) app:showTab(id) end)
end

-- Continue a history row: its chapter, or the next one once it was read.
function History:resume(row)
    local app, entry, target = self.app, row.entry, row.chapter
    if target and entry.read and entry.read[tostring(target.id)] then target = app:nextChapter(entry, target) or target end
    if target then app:openChapter(entry, target) else app:open("manga", { entry = entry }) end
end

-- Second tap on the History tab: resume the most recently read manga.
-- Nothing read yet: nothing happens.
function History:onTabReselect()
    local row = self.app:historyFeed()[1]
    if row then self:resume(row) end
end

function History:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
    self.app.covers:start(self.visible or {})
end
function History:onShown() self.app.covers:start(self.visible or {}) end
function History:onCoversUpdated() self:refresh() end

return History
