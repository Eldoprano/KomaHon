-- "Log in with your phone": client for komahon-backend's tracker login relay
-- (AniList, MyAnimeList, Shikimori, Bangumi, Kitsu, MangaUpdates).
-- Pure Lua (no UI), so tests load it directly.
--
-- The e-reader starts a session and shows its QR code (and a short code for
-- typing); the phone logs in to AniList / MyAnimeList with the server's
-- registered app; the e-reader polls until it gets the token, once. No client
-- id to set up and nothing to paste. The relay address comes from `login_url`
-- in buildconfig(.local).lua (or $MANGA_LIBRARY_LOGIN_URL); without one only
-- the manual login exists.
--
--   local s = Relay.start(http, base, "anilist")   -- {id, code, url, page, expires_in, interval}
--   local creds = Relay.finish(http, T, Relay.wait(http, base, s), base)
--
-- s.id is the session's secret (it alone picks up the token): never log it.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local Relay = {}
Relay.NAME = "Phone login"
-- Tracker id -> relay provider name. AniList, MAL, Shikimori and Bangumi log
-- in on their own site with the server's registered app; Kitsu and
-- MangaUpdates have no web login, so the relay shows a login form on the
-- phone and passes only the resulting token on ("password" kind).
Relay.PROVIDERS = { anilist = "anilist", mal = "mal", shikimori = "shikimori", bangumi = "bangumi",
    kitsu = "kitsu", mangaupdates = "mangaupdates" }
Relay.KIND = { kitsu = "password", mangaupdates = "password" }

-- https://host/..., or http://127.0.0.1 / localhost for local tests.
local function valid_base(v)
    if type(v) ~= "string" then return nil end
    v = v:gsub("/+$", "")
    if v:match("^https://[^%s/]+%.[^%s/]+") and not v:find("%s") then return v end
    if v:match("^http://127%.0%.0%.1[:/]") or v:match("^http://localhost[:/]") then return v end
    return nil
end
Relay.valid_base = valid_base

local function build_config(plugin_dir)
    local cfg = {}
    for _, name in ipairs({ "buildconfig.lua", "buildconfig.local.lua" }) do
        local ok, t = pcall(dofile, plugin_dir .. name)
        if ok and type(t) == "table" then for k, v in pairs(t) do cfg[k] = v end end
    end
    return cfg
end

--- Relay base address, e.g. https://example.org/api/komahon/login, or nil.
function Relay.url(plugin_dir)
    return valid_base(os.getenv("MANGA_LIBRARY_LOGIN_URL"))
        or valid_base(build_config(plugin_dir or HERE:gsub("trackers/$", "")).login_url)
end

function Relay.supports(tracker_id) return Relay.PROVIDERS[tracker_id] ~= nil end

local function post(http, base, path, body)
    local ok, res = pcall(http.request, http, {
        url = base .. path, method = "POST", full = true,
        headers = { ["Content-Type"] = "application/json", Accept = "application/json" },
        body = C.encode(body), max_bytes = 64 * 1024,
        ok_codes = { 200, 400, 401, 429, 500, 502, 503 },
        allow_http = base:match("^http://") ~= nil,  -- valid_base allows it for localhost only
        user_agent = C.USER_AGENT,
    })
    if not ok then C.fail(Relay.NAME, C.safe_error(res)) end
    local code = tonumber(res.code) or 200
    local data = C.decode(res.body)
    if type(data) ~= "table" then C.fail(Relay.NAME, "the login server sent an invalid answer (HTTP " .. code .. ")") end
    if code == 401 and path == "/refresh" then return nil end
    if code ~= 200 then
        -- The relay's own messages are short and contain no secrets.
        local msg = C.str(data.message)
        C.fail(Relay.NAME, msg and msg:sub(1, 200) or ("HTTP " .. code .. " from the login server"))
    end
    return data
end

--- Starts a session. Returns {id, code, url, page, expires_in, interval}.
function Relay.start(http, base, tracker_id)
    local provider = Relay.PROVIDERS[tracker_id]
    if not provider then C.fail(Relay.NAME, "not available for this tracker") end
    local s = post(http, base, "/start", { provider = provider })
    if not (C.str(s.id) and s.id:match("^%w+$") and C.str(s.code) and C.str(s.url)) then
        C.fail(Relay.NAME, "the login server sent an invalid answer")
    end
    local expires_in = math.max(30, math.min(C.int(s.expires_in) or 600, 1800))
    return {
        id = s.id, code = s.code, url = s.url, page = C.str(s.page),
        expires_in = expires_in, deadline = C.now() + expires_in + 5,
        interval = math.max(2, math.min(C.int(s.interval) or 3, 30)),
        provider = provider,
    }
end

--- One poll: {status = "pending", opened} | {status = "done", access_token, ...}
-- | {status = "expired"} | {status = "error", message}.
function Relay.poll(http, base, session)
    local r = post(http, base, "/poll", { id = session.id })
    local status = C.str(r.status)
    if status == "done" then
        if not C.str(r.access_token) then C.fail(Relay.NAME, "the login server sent no token") end
        return r
    elseif status == "pending" then
        return { status = "pending", opened = r.opened == true }
    elseif status == "error" then
        return { status = "error", message = C.str(r.message) and r.message:sub(1, 200) or "login failed" }
    end
    return { status = "expired" }
end

--- Polls until the phone finished or the session ran out; runs in a
-- background job. With opts.max_seconds it returns the last "pending" answer
-- after that long, so the UI can show progress between rounds (each round is
-- one fork on the e-reader). A network hiccup is retried. Returns the
-- "done" answer (with the tokens) or {status = "pending", opened}.
-- opts.sleep(seconds) and opts.now() (seconds) are for tests.
function Relay.wait(http, base, session, opts)
    opts = opts or {}
    local socket_ok, socket = pcall(require, "socket")
    local sleep = opts.sleep or function(s) if socket_ok then socket.sleep(s) end end
    local now = opts.now or C.now
    local started = now()
    local deadline = session.deadline or (started + session.expires_in + 5)
    local failures, last = 0, { status = "pending", opened = false }
    while true do
        sleep(session.interval)
        local ok, r = pcall(Relay.poll, http, base, session)
        if ok then
            failures = 0
            if r.status == "done" then return r end
            if r.status == "error" then C.fail(Relay.NAME, r.message) end
            if r.status == "expired" then C.fail(Relay.NAME, "the code expired; start again") end
            last = r
        else
            failures = failures + 1
            -- Ten failures in a row, or a round twice as long as asked: the
            -- relay or Wi-Fi is gone.
            if failures >= 10 or (opts.max_seconds and now() - started >= 2 * opts.max_seconds) then
                error(r, 0)
            end
        end
        if now() > deadline then C.fail(Relay.NAME, "the code expired; start again") end
        if opts.max_seconds and now() - started >= opts.max_seconds and failures == 0 then return last end
    end
end

--- Turns the relay's answer into the tracker's stored login (the same table
-- the manual login makes): checks the token against the tracker's API. When
-- renewing the token needs the server's client secret (done.relay_refresh),
-- the relay address is kept for T.refresh (Relay.renew).
function Relay.finish(http, T, done, base)
    local creds
    if T.loginWithTokens then creds = T.loginWithTokens(http, done)
    else creds = T.login(http, {}, { token = done.access_token }) end
    creds.via_relay = true
    if done.relay_refresh == true and valid_base(base) then creds.relay_url = valid_base(base) end
    return creds
end

--- Renews a token through the relay: {access_token, refresh_token?,
-- expires_in?, created_at?}, or nil when the tracker refused it (log in
-- again).
function Relay.refresh(http, base, tracker_id, refresh_token)
    base = valid_base(base)
    local provider = Relay.PROVIDERS[tracker_id]
    if not base or not provider then C.fail(Relay.NAME, "no login server for renewing this login") end
    local r = post(http, base, "/refresh", { provider = provider, refresh_token = refresh_token })
    if not r then return nil end
    if not C.str(r.access_token) then C.fail(Relay.NAME, "the login server sent no token") end
    return r
end

--- T.refresh for logins made through the relay whose renewal needs the
-- server (creds.relay_url). apply(creds, data) stores the new tokens.
function Relay.renew(http, T, creds, apply)
    if not C.str(creds.refresh_token) then C.fail(T.name, "login expired; log in again") end
    local data = Relay.refresh(http, creds.relay_url, T.id, creds.refresh_token)
    if not data then
        creds.token, creds.refresh_token, creds.expires = nil, nil, nil
        C.fail(T.name, "login expired; log in again")
    end
    apply(creds, data)
    return creds
end

return Relay
