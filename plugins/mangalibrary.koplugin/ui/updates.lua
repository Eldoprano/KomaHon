-- Updates tab: new chapters of library manga, grouped by day.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Updates = Kit.Screen:extend{ name = "mangalibrary_updates", keep_on_push = true }

function Updates:setup() self.page = 1; self.selected = {} end

local function day_label(t)
    local today = os.date("*t")
    local d = os.date("*t", t)
    local midnight = os.time{ year = today.year, month = today.month, day = today.day, hour = 0 }
    if t >= midnight then return "Today" end
    if t >= midnight - 86400 then return "Yesterday" end
    return os.date("%A, %d %B %Y", t):gsub(" 0", " ")
end

function Updates:build()
    local app, m = self.app, self.m
    local nsel = 0
    for _ in pairs(self.selected) do nsel = nsel + 1 end
    local y
    if nsel > 0 then
        y = self:topBar{ title = nsel .. " selected", selection = true, close_icon = true,
            back = function() self.selected = {}; self:refresh() end,
            actions = {
                { icon = "done_all", cb = function() self:markSelected(true) end },
                { icon = "download", cb = function() self:downloadSelected() end },
                { icon = "select_all", cb = function()
                    for _, row in ipairs(self.rows or {}) do self.selected[row.key .. "|" .. tostring(row.chapter.id)] = row end
                    self:refresh()
                end },
            } }
    else
        local last = app:pref("last_library_update")
        y = self:topBar{ title = "Updates",
            subtitle = app.update_status or (last and last > 0 and ("Library last updated " .. os.date("%d %b %H:%M", last)) or nil),
            actions = { { icon = "refresh", cb = function() app:updateLibrary() end, hold = function() app:cancelUpdate() end } } }
    end
    local rows = app:updatesFeed(300)
    self.rows = rows
    local nav_y = m.h - m.nav_h
    local pager_h = m.pager_h
    local bottom = nav_y - pager_h
    local row_h, head_h = S(64), S(30)
    local pages, cur, used, last_day = {}, {}, 0, nil
    for _, row in ipairs(rows) do
        local day = day_label(row.time)
        local need = row_h + ((day ~= last_day or #cur == 0) and head_h or 0)
        if used + need > bottom - y and #cur > 0 then pages[#pages + 1] = cur; cur, used, last_day = {}, 0, nil end
        if day ~= last_day then cur[#cur + 1] = { header = day }; used = used + head_h; last_day = day end
        cur[#cur + 1] = row; used = used + row_h
    end
    if #cur > 0 then pages[#pages + 1] = cur end
    self.total_pages = math.max(1, #pages)
    self.page = math.max(1, math.min(self.page, self.total_pages))
    if #rows == 0 then
        self:centerMessage(app:keptUpdatedCount() == 0
                and "No manga kept updated.\nTurn on Keep updated on a manga page."
                or "No recent updates.\nTap refresh to check the manga you keep updated.", y, bottom - y,
            { icon = "updates", button = "Update library", cb = function() app:updateLibrary() end })
    end
    local ry = y
    local visible = {}
    for _, row in ipairs(pages[self.page] or {}) do
        if row.header then
            self:text(row.header, m.pad, ry + S(6), m.w - 2 * m.pad, { size = 13, bold = true, color = Kit.DARK })
            ry = ry + head_h
        else
            local entry, chapter = row.entry, row.chapter
            local id = tostring(chapter.id)
            local skey = row.key .. "|" .. id
            local read = entry.read and entry.read[id]
            if self.selected[skey] then self:rect(0, ry, m.w, row_h, Kit.LIGHT) end
            local thumb_w = math.floor((row_h - S(10)) / 1.4)
            local item = app:coverItem(entry)
            visible[#visible + 1] = item
            self:rect(m.pad, ry + S(5), thumb_w, row_h - S(10), Kit.FAINT)
            self:image(app:coverPath(entry), m.pad, ry + S(5), thumb_w, row_h - S(10))
            local x = m.pad * 2 + thumb_w
            local tw = m.w - x - S(56)
            self:text(entry.manga.title or "", x, ry + S(9), tw, { size = 15, bold = not read, color = read and Kit.MID or Kit.BLACK })
            self:text(chapter.title or "", x, ry + S(35), tw, { size = 13, color = read and Kit.MID or Kit.DARK })
            local job = app:jobFor(entry, id)
            local ix, iy = m.w - m.pad - S(30), ry + math.floor((row_h - S(28)) / 2)
            if app:isKept(entry, id) then self:icon("downloaded", ix, iy, S(28))
            elseif job and job.status == "downloading" then
                self:text(job.total and job.total > 0 and (math.floor(100 * (job.done or 0) / job.total) .. "%") or "…",
                    ix - S(10), ry, S(48), { size = 12, bold = true, h = row_h, align = "center" })
            elseif job and job.status == "queued" then self:icon("queued", ix, iy, S(28))
            else self:icon("download", ix, iy, S(28)) end
            self:rect(x, ry + row_h - 1, m.w - x, 1, Kit.LIGHT)
            self:hit(0, ry, m.w - S(56), row_h, function()
                if next(self.selected) then return self:toggle(skey, row) end
                app:openChapter(entry, chapter)
            end, function() self:toggle(skey, row) end)
            self:hit(m.w - S(56), ry, S(56), row_h, function()
                if next(self.selected) then return self:toggle(skey, row) end
                if not app:isKept(entry, id) and not job then app:downloadChapters(entry, { chapter }); self:refresh()
                else app:open("manga", { entry = entry }) end
            end, function() self:toggle(skey, row) end)
            ry = ry + row_h
        end
    end
    self.visible = visible
    self:pager(self.page, self.total_pages, bottom, function(p) self:goPage(p) end)
    self:bottomNav("updates", function(id) app:showTab(id) end)
end

function Updates:toggle(skey, row)
    self.selected[skey] = not self.selected[skey] and row or nil
    self:refresh()
end
function Updates:markSelected(value)
    for _, row in pairs(self.selected) do self.app:markRead(row.entry, { row.chapter.id }, value) end
    self.selected = {}
    self:refresh()
end
function Updates:downloadSelected()
    for _, row in pairs(self.selected) do self.app:downloadChapters(row.entry, { row.chapter }) end
    self.selected = {}
    self:refresh()
end
-- Second tap on the Updates tab: the download queue, as in Mihon.
function Updates:onTabReselect() self.app:open("downloads") end

function Updates:goPage(p)
    if p < 1 or p > (self.total_pages or 1) or p == self.page then return end
    self.page = p
    self:refresh("partial")
    self.app.covers:start(self.visible or {})
end
function Updates:onShown() self.app.covers:start(self.visible or {}) end
function Updates:onCoversUpdated() self:refresh() end
function Updates:onAppChanged(reason)
    if not Kit.quietChange(reason) then self:refresh() end
end

return Updates
