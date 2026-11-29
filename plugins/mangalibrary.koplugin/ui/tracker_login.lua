-- Tracker login: shows a QR code / URL to open on a phone, then accepts the
-- pasted token or code, or a username and password, depending on the service.
local UIManager = require("ui/uimanager")
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Kit = dofile(HERE .. "kit.lua")
local S = Kit.S

local Login = Kit.Screen:extend{ name = "mangalibrary_tracker_login", swipe_back = true }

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
end

function Login:build()
    local app, m, t = self.app, self.m, self.tracker
    local y = self:topBar{ title = "Log in to " .. t.name, back = function() app:pop() end }
    local help = t.login_help or ""
    local h = self:textbox(help, m.pad, y + m.pad, m.w - 2 * m.pad, S(220), { size = 14 })
    y = y + m.pad + math.min(h, S(220)) + m.pad
    local bw = m.w - 2 * m.pad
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
