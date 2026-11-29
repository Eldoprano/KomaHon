-- Statistics (Mihon's More → Statistics).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Stats = Kit.Screen:extend{ name = "mangalibrary_stats", swipe_back = true }

function Stats:build()
    local app, m = self.app, self.m
    local y = self:topBar{ title = "Statistics", back = function() app:pop() end }
    local total, started, completed, chapters, read, downloaded, tracked = 0, 0, 0, 0, 0, 0, 0
    local by_source = {}
    for _, entry in ipairs(app:favorites()) do
        total = total + 1
        local n, r = #(entry.chapters or {}), app:readCount(entry)
        chapters, read = chapters + n, read + r
        if r > 0 then started = started + 1 end
        if n > 0 and r == n then completed = completed + 1 end
        downloaded = downloaded + app:downloadedCount(entry)
        if entry.trackers and next(entry.trackers) then tracked = tracked + 1 end
        by_source[entry.source] = (by_source[entry.source] or 0) + 1
    end
    local function block(title, rows)
        self:text(title, m.pad, y + S(10), m.w, { size = 14, bold = true, color = Kit.DARK })
        y = y + S(38)
        local cw = math.floor((m.w - 2 * m.pad) / #rows)
        for i, row in ipairs(rows) do
            self:text(tostring(row[1]), m.pad + (i - 1) * cw, y, cw, { size = 24, bold = true, align = "center" })
            self:text(row[2], m.pad + (i - 1) * cw, y + S(36), cw, { size = 12, color = Kit.DARK, align = "center" })
        end
        y = y + S(66)
        self:rect(m.pad, y, m.w - 2 * m.pad, 1, Kit.LIGHT)
    end
    block("Overview", { { total, "In library" }, { completed, "Completed" }, { tracked, "Tracked" } })
    block("Chapters", { { chapters, "Total" }, { read, "Read" }, { downloaded, "Downloaded" } })
    block("Progress", { { started, "Started" }, { total - started, "Not started" },
        { chapters > 0 and (math.floor(100 * read / chapters) .. "%") or "–", "Read" } })
    self:text("By source", m.pad, y + S(10), m.w, { size = 14, bold = true, color = Kit.DARK })
    y = y + S(40)
    local ids = {}
    for id in pairs(by_source) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return by_source[a] > by_source[b] end)
    for _, id in ipairs(ids) do
        if y > m.h - S(40) then break end
        self:text(app:sourceName(id), m.pad, y, m.w - 2 * m.pad - S(60), { size = 14 })
        self:text(tostring(by_source[id]), m.w - m.pad - S(60), y, S(60), { size = 14, bold = true, align = "right" })
        y = y + S(30)
    end
end

return Stats
