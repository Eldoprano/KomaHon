-- Tracker login.
--
-- Phone login (every tracker the build's login relay supports, see
-- trackers/relay.lua): the screen shows a QR code and a short code; the user
-- logs in on their phone and this screen finishes by itself. When the server
-- has not set a tracker up, the screen switches to the manual login.
--
-- Manual login (every tracker, and the fallback): shows a QR code / URL to
-- open on a phone, then accepts the pasted token or code, or a username and
-- password, depending on the service.
local UIManager = require("ui/uimanager")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Login = Kit.Screen:extend{ name = "mangalibrary_tracker_login", swipe_back = true }

-- Each round of polling is one background job (one fork) this long; between
-- rounds the screen updates its status line.
Login.ROUND_SECONDS = 30

function Login:setup()
    local t = self.tracker
    self.cfg = (self.app.settings:readSetting("tracker_config") or {})[t.id] or {}
    local ok, url = pcall(function() return t.loginUrl and t.loginUrl(self.cfg) end)
    self.url = ok and url or nil
    self.url_error = not ok and tostring(url) or nil
    -- loginUrl may create a one-time PKCE verifier: persist it so the code
    -- can still be exchanged after a restart (e.g. a USB session).
    local all = self.app.settings:readSetting("tracker_config") or {}
    all[t.id] = self.cfg
    self.app.settings:saveSetting("tracker_config", all)
    self.app:saveSettings()
    if self.Relay == nil then
        local rok, Relay = pcall(dofile, self.app.HERE .. "trackers/relay.lua")
        self.Relay = rok and Relay or false
        self.relay_url = rok and Relay.supports(t.id) and not (self.app.relay_unavailable or {})[t.id]
            and Relay.url(self.app.HERE) or nil
        if self.relay_url and self.mode == nil then
            self.mode = "phone"
            -- Ask for Wi-Fi and a code right away: the user tapped "Log in".
            if not self.no_autostart then UIManager:nextTick(function() self:startPhone() end) end
        end
    end
    self.mode = self.mode or "manual"
    if not self.wrapped_back then
        self.wrapped_back = true
        self.on_closed = function()
            -- Popped (not covered by another screen): stop waiting.
            if not self.hidden_by_push then self:stopPhone() end
        end
    end
end

function Login:build()
    if self.mode == "phone" then return self:buildPhone() end
    return self:buildManual()
end

-- ----------------------------------------------------------- phone login
function Login:buildPhone()
    local app, m, t = self.app, self.m, self.tracker
    local y = self:topBar{ title = "Log in to " .. t.name, back = function() app:pop() end }
    local bw = m.w - 2 * m.pad
    local s, phase = self.session, self.phase or "idle"
    local bottom_h = S(56) + m.pad
    if phase == "waiting" and s then
        local step2 = self:isPasswordKind() and ("2. Enter your " .. t.name .. " login there.")
            or ("2. Log in to " .. t.name .. " there and allow access.")
        self:textbox("1. Scan this code with your phone's camera.\n" .. step2 ..
            "\n3. Wait here: KomaHon logs in by itself.", m.pad, y + m.pad, bw, S(96), { size = 14 })
        y = y + m.pad + S(100)
        local qr_size = math.min(m.w - 4 * m.pad, m.h - y - S(250) - bottom_h)
        qr_size = math.max(S(160), math.min(qr_size, S(420)))
        local ok, QRWidget = pcall(require, "ui/widget/qrwidget")
        if ok then
            local qr = QRWidget:new{ text = s.url, width = qr_size, height = qr_size }
            if qr.image then
                local size = qr:getSize()
                self:widget(qr, math.floor((m.w - size.w) / 2), y)
                y = y + size.h + m.pad
            end
        end
        if s.page then
            self:text("No camera? Open this address on any phone or computer:", m.pad, y, bw, { size = 13, color = Kit.DARK, align = "center" })
            y = y + S(24)
            self:text((s.page:gsub("^https://", "")), m.pad, y, bw, { size = 14, bold = true, align = "center" })
            y = y + S(30)
            self:text("and enter the code", m.pad, y, bw, { size = 13, color = Kit.DARK, align = "center" })
            y = y + S(22)
        end
        self:text(s.code, m.pad, y, bw, { size = 30, bold = true, align = "center" })
        y = y + S(52)
        self:text(self:phoneStatus(), m.pad, y, bw, { size = 14, align = "center" })
    elseif phase == "starting" or phase == "finishing" then
        self:centerMessage(phase == "starting" and "Getting a login code…" or
            ("Logged in on the phone.\nChecking the login with " .. t.name .. "…"), y, m.h - y - bottom_h)
    else
        local text = self.phone_error and ("Phone login failed:\n" .. self.phone_error) or
            ("Log in on your phone: KomaHon shows a QR code, you scan it and log in to " .. t.name ..
             " there. Nothing to type here." .. (self:isPasswordKind() and
             ("\n\nYour password goes from the phone to " .. t.name .. " once; it is not kept.") or ""))
        self:centerMessage(text, y, m.h - y - bottom_h - S(60))
        self:button(self.phone_error and "Try again" or "Show QR code", m.pad * 3, m.h - bottom_h - S(66),
            m.w - 6 * m.pad, S(50), function() self:startPhone() end, "filled")
    end
    -- Bottom row: cancel (while waiting) and the manual way.
    local by = m.h - bottom_h
    local half = math.floor((bw - m.gap) / 2)
    if phase == "waiting" or phase == "starting" then
        self:button("Cancel", m.pad, by, half, S(48), function() self:stopPhone(); app:pop() end)
        self:button("Other ways to log in", m.pad + half + m.gap, by, half, S(48), function() self:showManual() end)
    else
        self:button("Other ways to log in", m.pad, by, bw, S(48), function() self:showManual() end)
    end
end

function Login:isPasswordKind()
    return self.Relay and self.Relay.KIND and self.Relay.KIND[self.tracker.id] == "password"
end

function Login:phoneStatus()
    local s = self.session
    local left = s and s.deadline and math.max(0, s.deadline - os.time()) or 0
    local mins = math.max(1, math.ceil(left / 60))
    local when = "code valid for " .. mins .. (mins == 1 and " more minute" or " more minutes")
    if self.opened then return "Phone connected: finish the login there (" .. when .. ")" end
    return "Waiting for your phone… (" .. when .. ")"
end

function Login:showManual()
    self:stopPhone()
    self.mode = "manual"
    self:refresh()
end

function Login:stopPhone()
    self.phone_token = (self.phone_token or 0) + 1  -- results of older jobs are ignored
    if self.phone_job then pcall(self.phone_job.cancel, self.phone_job); self.phone_job = nil end
    if self.standby_blocked then
        self.standby_blocked = false
        pcall(UIManager.allowStandby, UIManager)
    end
    self.session, self.phase, self.opened = nil, nil, nil
end

-- Trackers the server has not set up fall back to the manual login (for the
-- rest of this KOReader session: app.relay_unavailable).
function Login:phoneFailed(err)
    self:stopPhone()
    local msg = tostring(err or "error"):gsub("^Phone login: ", "")
    if msg:find("not set up on this server", 1, true) then
        self.app.relay_unavailable = self.app.relay_unavailable or {}
        self.app.relay_unavailable[self.tracker.id] = true
        self.mode, self.relay_url = "manual", nil
        if not self.closed then self:refresh() end
        return
    end
    self.phone_error = msg
    if not self.closed then self:refresh() end
end

function Login:startPhone()
    local app, t, Relay, base = self.app, self.tracker, self.Relay, self.relay_url
    if self.closed or self.mode ~= "phone" or not base then return end
    self:stopPhone()
    self.phone_error = nil
    local token = self.phone_token
    local function current() return token == self.phone_token and not self.closed end
    self.phase = "starting"; self:refresh()
    app:online(function()
        if not current() then return end
        local job = app:job(function(http) return Relay.start(http, base, t.id) end, function(s)
            if not current() then return end
            self.session, self.phase, self.opened = s, "waiting", false
            if not self.standby_blocked then
                -- Keep the Kobo from dozing off between polls.
                self.standby_blocked = pcall(UIManager.preventStandby, UIManager)
            end
            self:refresh()
            self:pollRound(token)
        end, function(err)
            if current() then self:phoneFailed(err) end
        end, { timeout = 60 })
        -- (Test runs finish the job inline, before this line.)
        if current() and self.phase == "starting" then self.phone_job = job end
    end, { declined = function() if current() then self:phoneFailed("Wi-Fi is off.") end end })
end

function Login:pollRound(token)
    local app, t, Relay, base, s = self.app, self.tracker, self.Relay, self.relay_url, self.session
    local function current() return token == self.phone_token and not self.closed end
    if not current() or not s then return end
    self.phone_job = nil
    -- One fork per round: poll every few seconds in the child; when the phone
    -- is done, check the token with the tracker there too.
    local job = app:job(function(http)
        local r = Relay.wait(http, base, s, { max_seconds = self.ROUND_SECONDS })
        if r.status ~= "done" then return r end
        return { status = "done", creds = Relay.finish(http, t, r, base) }
    end, function(r)
        if not current() then return end
        if type(r) ~= "table" then return self:phoneFailed("no answer") end
        if r.status == "done" and type(r.creds) == "table" then
            return self:phoneDone(r.creds)
        end
        self.opened = r.opened == true
        -- One fast partial repaint per round: status line and minutes left.
        if not self.hidden_by_push then self:refresh() end
        self:pollRound(token)
    end, function(err)
        if current() then self:phoneFailed(err) end
    end, { timeout = self.ROUND_SECONDS + 90 })
    if current() and not self.phone_job then self.phone_job = job end
end

function Login:phoneDone(creds)
    local app, t = self.app, self.tracker
    self:stopPhone()
    local all = app.settings:readSetting("trackers") or {}
    all[t.id] = creds
    app.settings:saveSetting("trackers", all); app:saveSettings()
    local name = creds.username or creds.name
    app:message("Logged in to " .. t.name .. (name and (" as " .. tostring(name)) or "") .. ".")
    if self.on_done then self.on_done() end
    app:pop()
end

-- ---------------------------------------------------------- manual login
function Login:buildManual()
    local app, m, t = self.app, self.m, self.tracker
    local y = self:topBar{ title = "Log in to " .. t.name, back = function() app:pop() end }
    local bw = m.w - 2 * m.pad
    if self.relay_url then
        self:button("Log in with your phone instead", m.pad, y + m.pad, bw, S(46), function()
            self.mode = "phone"; self.phone_error = nil; self:startPhone()
        end, "filled")
        y = y + m.pad + S(56)
    end
    local help = t.login_help or ""
    local h = self:textbox(help, m.pad, y + m.pad, bw, S(220), { size = 14 })
    y = y + m.pad + math.min(h, S(220)) + m.pad
    if t.needs_client_id then
        self:button("Set client ID" .. (self.cfg.client_id and " (set)" or ""), m.pad, y, bw, S(46), function()
            app:input(t.name .. " client ID", self.cfg.client_id or "", function(text)
                local all = app.settings:readSetting("tracker_config") or {}
                all[t.id] = all[t.id] or {}
                all[t.id].client_id = text:match("^%s*(.-)%s*$")
                app.settings:saveSetting("tracker_config", all); app:saveSettings()
                self:setup(); self:refresh()
            end)
        end)
        y = y + S(56)
    end
    if self.url then
        self:button("Show login link as QR code", m.pad, y, bw, S(46), function()
            local ok, QRMessage = pcall(require, "ui/widget/qrmessage")
            if ok then UIManager:show(QRMessage:new{ text = self.url, width = m.w, height = m.w })
            else app:message(self.url) end
        end, "outline", "public")
        y = y + S(56)
        self:textbox(self.url, m.pad, y, bw, S(70), { size = 11, color = Kit.DARK })
        y = y + S(80)
    elseif self.url_error then
        self:textbox(self.url_error, m.pad, y, bw, S(60), { size = 12, color = Kit.DARK })
        y = y + S(70)
    end
    if t.login_kind == "password" then
        self:button("Enter username and password", m.pad, y, bw, S(50), function() self:password() end, "filled")
    else
        self:button((t.login_kind == "oauth_pkce_code_paste" or t.login_kind == "oauth_code_paste") and "Paste authorization code" or "Paste access token",
            m.pad, y, bw, S(50), function() self:paste() end, "filled")
    end
    y = y + S(64)
    self:textbox("Tip: you can also put the token in a text file named mangalibrary-" .. t.id ..
        "-token.txt in KOReader's settings folder over USB, then tap below.", m.pad, y, bw, S(60), { size = 12, color = Kit.DARK })
    y = y + S(64)
    self:button("Import token file", m.pad, y, bw, S(44), function() self:importFile() end)
end

function Login:finish(input)
    local app, t = self.app, self.tracker
    self.status = "Logging in…"
    app:job(function(http) return t.login(http, self.cfg, input) end, function(creds)
        local all = app.settings:readSetting("trackers") or {}
        all[t.id] = creds
        app.settings:saveSetting("trackers", all); app:saveSettings()
        local name = type(creds) == "table" and (creds.username or creds.name)
        app:message("Logged in to " .. t.name .. (name and (" as " .. tostring(name)) or "") .. ".")
        if self.on_done then self.on_done() end
        app:pop()
    end, function(err)
        app:message("Login failed:\n" .. tostring(err))
    end, { timeout = 60 })
end

function Login:paste()
    self.app:input(self.tracker.name, "", function(text)
        text = text:match("^%s*(.-)%s*$")
        if text ~= "" then self:finish({ token = text, code = text, verifier = self.cfg.verifier }) end
    end, { password = true })
end

function Login:password()
    local app = self.app
    app:input(self.tracker.name .. " username or e-mail", "", function(user)
        app:input("Password", "", function(pass)
            self:finish({ username = user, password = pass })
        end, { password = true })
    end)
end

function Login:importFile()
    local DataStorage = require("datastorage")
    local path = DataStorage:getSettingsDir() .. "/mangalibrary-" .. self.tracker.id .. "-token.txt"
    local f = io.open(path, "rb")
    if not f then return self.app:message("File not found:\n" .. path) end
    local text = (f:read("*a") or ""):match("^%s*(.-)%s*$")
    f:close()
    os.remove(path)
    if text == "" then return self.app:message("The file is empty.") end
    self:finish({ token = text, code = text, verifier = self.cfg.verifier })
end

return Login
