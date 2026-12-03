-- Restore from your phone: shows a QR code; the phone page encrypts the chosen
-- Mihon backup and uploads it; this screen downloads, decrypts and saves it,
-- then hands the file to on_file(path) (the backup screen restores it).
-- See phonebackup.lua for the protocol and the encryption.
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Phone = Kit.Screen:extend{ name = "mangalibrary_backup_phone", swipe_back = true }

-- Each round of polling is one background job (one fork) this long.
Phone.ROUND_SECONDS = 30

function Phone:setup()
    if self.PB == nil then
        local ok, PB = pcall(dofile, self.app.HERE .. "phonebackup.lua")
        self.PB = ok and PB or false
        self.base = ok and PB.url(self.app.HERE) or nil
        if self.base and not self.no_autostart then UIManager:nextTick(function() self:start() end) end
    end
    if not self.wrapped_back then
        self.wrapped_back = true
        self.on_closed = function()
            if not self.hidden_by_push then self:stop() end
        end
    end
end

function Phone:build()
    local app, m = self.app, self.m
    local y = self:topBar{ title = "Restore from your phone", back = function() self:stop(); app:pop() end }
    local bw = m.w - 2 * m.pad
    local s, phase = self.session, self.phase or "idle"
    local bottom_h = S(56) + m.pad
    if phase == "waiting" and s then
        self:textbox("1. Scan this code with your phone's camera.\n" ..
            "2. Choose your Mihon backup there (in Mihon: Settings → Data and storage → Create backup).\n" ..
            "3. Wait here: KomaHon restores it by itself.", m.pad, y + m.pad, bw, S(120), { size = 14 })
        y = y + m.pad + S(124)
        local qr_size = math.min(m.w - 4 * m.pad, m.h - y - S(170) - bottom_h)
        qr_size = math.max(S(160), math.min(qr_size, S(420)))
        local ok, QRWidget = pcall(require, "ui/widget/qrwidget")
        if ok then
            local qr = QRWidget:new{ text = self.PB.qrUrl(s, self.key), width = qr_size, height = qr_size }
            if qr.image then
                local size = qr:getSize()
                self:widget(qr, math.floor((m.w - size.w) / 2), y)
                y = y + size.h + m.pad
            end
        end
        self:textbox("The file is encrypted on your phone; only this e-reader can open it. " ..
            "The server deletes it once it is here.", m.pad, y, bw, S(44), { size = 12, color = Kit.DARK, align = "center" })
        y = y + S(52)
        self:text(self:status(), m.pad, y, bw, { size = 14, align = "center" })
    elseif phase == "starting" or phase == "receiving" then
        self:centerMessage(phase == "starting" and "Getting a code…" or
            ("Backup uploaded" .. (self.size and (" (" .. self.PB.kb(self.size) .. ")") or "") ..
             ".\n" .. (self.progress_text or "Downloading and decrypting it…")), y, m.h - y - bottom_h - S(30))
        if phase == "receiving" and self.progress_frac then
            local bx, bw2, by = m.pad * 3, m.w - 6 * m.pad, m.h - bottom_h - S(40)
            self:rect(bx, by, bw2, S(10), Kit.LIGHT)
            self:rect(bx, by, math.floor(bw2 * math.max(0, math.min(1, self.progress_frac))), S(10), Kit.BLACK)
            self:border(bx, by, bw2, S(10), 1, Kit.BLACK)
        end
    elseif not self.base then
        self:centerMessage("Restoring from your phone is not available in this build.\n\n" ..
            "Copy the backup over USB into the " .. app:downloadDir() .. "/backups folder instead.",
            y, m.h - y - bottom_h, { icon = "storage" })
    else
        local text = self.error and ("Upload from your phone failed:\n" .. self.error) or
            "KomaHon shows a QR code; scan it with your phone and choose your Mihon backup there."
        self:centerMessage(text, y, m.h - y - bottom_h - S(60))
        self:button(self.error and "Try again" or "Show QR code", m.pad * 3, m.h - bottom_h - S(66),
            m.w - 6 * m.pad, S(50), function() self:start() end, "filled")
    end
    if phase == "waiting" or phase == "starting" then
        self:button("Cancel", m.pad, m.h - bottom_h, bw, S(48), function() self:stop(); app:pop() end)
    end
end

function Phone:status()
    local s = self.session
    local left = s and s.deadline and math.max(0, s.deadline - os.time()) or 0
    local mins = math.max(1, math.ceil(left / 60))
    local when = "code valid for " .. mins .. (mins == 1 and " more minute" or " more minutes")
    if self.opened then return "Phone connected: choose the backup there (" .. when .. ")" end
    return "Waiting for your phone… (" .. when .. ")"
end

function Phone:stop()
    self.token = (self.token or 0) + 1  -- results of older jobs are ignored
    if self.job then pcall(self.job.cancel, self.job); self.job = nil end
    if self.standby_blocked then
        self.standby_blocked = false
        pcall(UIManager.allowStandby, UIManager)
    end
    self.session, self.phase, self.opened, self.key, self.size = nil, nil, nil, nil, nil
    self.progress_text, self.progress_frac, self.watch = nil, nil, nil
end

-- While the download and decryption run in another process, the files they
-- write tell how far they are (PB.progress); shown every 2 s.
function Phone:watchProgress(token, path)
    local mark = {}
    self.watch = mark
    local function tick()
        if self.watch ~= mark or token ~= self.token or self.closed then return end
        local text, frac = self.PB.progress(path, self.size)
        if text ~= self.progress_text or frac ~= self.progress_frac then
            self.progress_text, self.progress_frac = text, frac
            if not self.hidden_by_push then self:refresh() end
        end
        UIManager:scheduleIn(2, tick)
    end
    UIManager:scheduleIn(1, tick)
end

function Phone:failed(err)
    self:stop()
    self.error = tostring(err or "error"):gsub("^Phone backup: ", "")
    if not self.closed then self:refresh() end
end

function Phone:start()
    local app, PB, base = self.app, self.PB, self.base
    if self.closed or not base then return end
    self:stop()
    self.error = nil
    local token = self.token
    local function current() return token == self.token and not self.closed end
    local ok, key = pcall(PB.newKey)
    if not ok then return self:failed(key) end
    self.phase = "starting"; self:refresh()
    app:online(function()
        if not current() then return end
        local job = app:job(function(http) return PB.start(http, base) end, function(s)
            if not current() then return end
            self.session, self.key, self.phase, self.opened = s, key, "waiting", false
            if not self.standby_blocked then
                self.standby_blocked = pcall(UIManager.preventStandby, UIManager)
            end
            self:refresh()
            self:round(token)
        end, function(err)
            if current() then self:failed(err) end
        end, { timeout = 60 })
        -- (Test runs finish the job inline, before this line.)
        if current() and self.phase == "starting" then self.job = job end
    end, { declined = function() if current() then self:failed("Wi-Fi is off.") end end })
end

function Phone:round(token)
    local app, PB, base, s = self.app, self.PB, self.base, self.session
    local function current() return token == self.token and not self.closed end
    if not current() or not s then return end
    self.job = nil
    local job = app:job(function(http)
        return PB.wait(http, base, s, { max_seconds = self.ROUND_SECONDS })
    end, function(r)
        if not current() then return end
        if type(r) ~= "table" then return self:failed("no answer") end
        if r.status == "uploaded" then
            self.size = r.size
            return self:receive(token)
        end
        self.opened = r.opened == true
        if not self.hidden_by_push then self:refresh() end
        self:round(token)
    end, function(err)
        if current() then self:failed(err) end
    end, { timeout = self.ROUND_SECONDS + 90 })
    if current() and not self.job then self.job = job end
end

function Phone:receive(token)
    local app, PB, base, s, key = self.app, self.PB, self.base, self.session, self.key
    local function current() return token == self.token and not self.closed end
    self.job = nil
    self.phase = "receiving"; self.progress_text, self.progress_frac = "Starting…", nil
    self:refresh()
    local root = app:downloadDir()
    local dir = root .. "/backups"
    local path = dir .. "/from_phone_" .. os.date("%Y-%m-%d_%H-%M-%S") .. ".tachibk"
    if lfs.attributes(root, "mode") ~= "directory" then lfs.mkdir(root) end
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    self:watchProgress(token, path)
    local job = app:job(function(http)
        return PB.receive(http, base, s, key, path)
    end, function(saved)
        if not current() then return end
        self:stop()
        local on_file = self.on_file
        app:pop()
        if on_file then on_file(saved or path) end
    end, function(err)
        if current() then self:failed(err) end
    end, { timeout = 300 })
    if current() and not self.job and self.phase == "receiving" then self.job = job end
end

return Phone
