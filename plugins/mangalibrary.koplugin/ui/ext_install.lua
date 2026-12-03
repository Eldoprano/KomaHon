-- Pick extensions to install on the Suwayomi server, then install them one
-- after another with the progress of each in the list. Used after a backup
-- restore and by Browse → Extensions → "Install all".
--
-- args: items = { { name =, count = manga that need it, ... } } (anything
--         else in an item goes back to install untouched),
--       missing = { { name =, count = } } extensions no repo of the server has,
--       install = function(item, cb) cb(err) end  (one at a time),
--       finish = function(cb) end   (optional: reload lists once at the end),
--       on_finish = function(installed, failed) end  (once; also when the
--         page is left, skipped or closed early),
--       title, intro.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local ExtInstall = Kit.Screen:extend{ name = "mangalibrary_ext_install", swipe_back = true }

ExtInstall.HINT = "The server installs each extension in the background. This can take about a minute each; you can leave this page."

local function manga_text(n)
    n = tonumber(n)
    if not n then return nil end
    return n .. " manga"
end
ExtInstall.mangaText = manga_text

function ExtInstall:setup()
    self.page = 1
    self.phase = "pick"
    self.checked = {}
    for i = 1, #(self.items or {}) do self.checked[i] = true end
    self.state = {}
    self.installed, self.failed = 0, {}
    self.on_back = function() self:leave() end
end

function ExtInstall:selected()
    local list = {}
    for i, item in ipairs(self.items) do if self.checked[i] then list[#list + 1] = i end end
    return list
end

-- Rows of the list: the items, then (when any) a header and the extensions
-- the server cannot offer.
function ExtInstall:rows()
    local rows = {}
    for i, item in ipairs(self.items) do rows[#rows + 1] = { kind = "item", i = i, item = item } end
    if #(self.missing or {}) > 0 and self.phase == "pick" then
        rows[#rows + 1] = { kind = "header", text = "Not on the server" }
        for _, u in ipairs(self.missing) do rows[#rows + 1] = { kind = "missing", item = u } end
    end
    return rows
end

function ExtInstall:build()
    local m = self.m
    local n_sel = #self:selected()
    local subtitle
    if self.phase == "pick" then subtitle = n_sel .. " of " .. #self.items .. " selected"
    elseif self.phase == "run" then subtitle = self.status
    else subtitle = self.installed .. " installed" .. (#self.failed > 0 and (", " .. #self.failed .. " failed") or "") end
    local y = self:topBar{ title = self.title or "Install extensions", subtitle = subtitle, back = function() self:leave() end,
        actions = self.phase == "pick" and #self.items > 1 and { { icon = n_sel == #self.items and "checkbox" or "checkbox_blank",
            cb = function() self:toggleAll() end } } or nil }
    local footer_h = S(60)
    local text = self.phase == "run" and ExtInstall.HINT or (self.phase == "pick" and self.intro) or nil
    if text then
        self:textbox(text, m.pad, y + S(6), m.w - 2 * m.pad, S(56), { size = 14, color = Kit.DARK })
        y = y + S(64)
    end
    local bottom = m.h - footer_h - m.pager_h
    local row_h = S(58)
    local rows = self:rows()
    local per = math.max(1, math.floor((bottom - y) / row_h))
    self.per_page = per
    self.total_pages = math.max(1, math.ceil(#rows / per))
    self.page = math.max(1, math.min(self.page, self.total_pages))
    local first = (self.page - 1) * per + 1
    for idx = first, math.min(#rows, first + per - 1) do
        local row = rows[idx]
        local ry = y + (idx - first) * row_h
        if row.kind == "header" then
            self:text(row.text, m.pad, ry + S(16), m.w - 2 * m.pad, { size = 13, bold = true, color = Kit.DARK })
        else
            local item = row.item
            local sub = manga_text(item.count)
            local right
            if row.kind == "missing" then
                sub = (sub and (sub .. " missing") or "Missing") .. " · no extension in the server's repos"
            elseif self.phase == "pick" then
                self:icon(self.checked[row.i] and "checkbox" or "checkbox_blank", m.pad, ry + math.floor((row_h - S(26)) / 2), S(26))
                self:hit(0, ry, m.w, row_h, function()
                    self.checked[row.i] = not self.checked[row.i]
                    self:refresh()
                end)
            else
                local st = self.state[row.i]
                right = st == "done" and "Installed" or st == "failed" and "Failed" or st == "running" and "Installing…"
                    or (self.checked[row.i] and "Waiting" or "Not selected")
                if st == "failed" and self.errors and self.errors[row.i] then sub = tostring(self.errors[row.i]):sub(1, 70) end
            end
            local tx = row.kind == "item" and self.phase == "pick" and (m.pad * 2 + S(26)) or m.pad
            local tw = m.w - tx - m.pad - (right and S(120) or 0)
            local bold = row.kind == "item" and (self.phase == "pick" or self.state[row.i] == "running")
            self:text(tostring(item.name), tx, ry + S(6), tw, { size = 16, bold = bold,
                color = row.kind == "missing" and Kit.DARK or Kit.BLACK })
            if sub then self:text(sub, tx, ry + S(31), tw, { size = 12, color = Kit.DARK }) end
            if right then self:text(right, m.w - m.pad - S(116), ry, S(116), { size = 13, h = row_h, align = "right",
                bold = self.state[row.i] == "running" }) end
        end
        self:rect(m.pad, ry + row_h - 1, m.w - 2 * m.pad, 1, Kit.LIGHT)
    end
    self:pager(self.page, self.total_pages, bottom, function(p)
        self.page = p
        self:refresh("flashui")
    end)
    local fy, fh = m.h - footer_h + S(9), footer_h - S(18)
    if self.phase == "pick" then
        local bw = math.floor((m.w - 3 * m.pad) / 2)
        self:button(#self.items > 0 and "Not now" or "Close", m.pad, fy, bw, fh, function() self:leave() end, "outline")
        if n_sel > 0 then
            self:button("Install (" .. n_sel .. ")", 2 * m.pad + bw, fy, bw, fh, function() self:run() end, "filled")
        end
    elseif self.phase == "done" then
        self:button("Done", m.pad, fy, m.w - 2 * m.pad, fh, function() self:leave() end, "filled")
    end
end

function ExtInstall:toggleAll()
    local all = #self:selected() == #self.items
    for i = 1, #self.items do self.checked[i] = not all end
    self:refresh()
end

function ExtInstall:onAppChanged() end

function ExtInstall:run()
    local list = self:selected()
    if #list == 0 or self.phase ~= "pick" then return end
    self.phase, self.errors = "run", {}
    local function step(k)
        local i = list[k]
        if not i then return self:finishRun() end
        self.state[i] = "running"
        self.status = "Installing " .. k .. "/" .. #list .. ": " .. tostring(self.items[i].name)
        -- Show the row of the extension being installed.
        local rows = self:rows()
        for idx, row in ipairs(rows) do
            if row.i == i then self.page = math.ceil(idx / math.max(1, self.per_page or 5)); break end
        end
        if not self.closed then self:refresh() end
        self.install(self.items[i], function(err)
            if err then
                self.state[i] = "failed"
                self.failed[#self.failed + 1] = tostring(self.items[i].name) .. ": " .. tostring(err):sub(1, 80)
                self.errors[i] = err
            else
                self.state[i] = "done"
                self.installed = self.installed + 1
            end
            step(k + 1)
        end)
    end
    step(1)
end

function ExtInstall:finishRun()
    local function done()
        self.phase, self.status = "done", nil
        if not self.closed then self:refresh() end
        if self.closed then self:report() end
    end
    if self.finish then
        self.status = "Loading sources…"
        if not self.closed then self:refresh() end
        return self.finish(done)
    end
    done()
end

-- on_finish runs once: when the work is over (or there was none).
function ExtInstall:report()
    if self.reported then return end
    self.reported = true
    if self.on_finish then self.on_finish(self.installed, self.failed) end
end

function ExtInstall:leave()
    if self.phase == "run" then
        -- The installs go on in the background; the result is reported
        -- when they are over.
        self.closed_early = true
        self.app:pop()
        return
    end
    self.app:pop()
    self:report()
end

return ExtInstall
