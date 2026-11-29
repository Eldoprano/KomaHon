-- MyAnimeList tracker (API v2, OAuth 2 authorization code + PKCE "plain").
-- MAL requires a registered client: the user creates their own (free) API
-- client and enters its Client ID. See TRACKING.md. Mirrors Mihon's
-- data/track/myanimelist: statuses, is_rereading, 0-10 score, ISO dates.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local T = {
    id = "mal",
    name = "MyAnimeList",
    site = "https://myanimelist.net",
    login_kind = "oauth_pkce_code_paste",
    needs_client_id = true,
    supports = { dates = true, remove = true, rereading = true, score = true },
    statuses = C.statuses({ "reading", "completed", "on_hold", "dropped", "plan_to_read", "rereading" }),
    score_format = C.points(10, 1),
    login_help = table.concat({
        "One-time setup on a phone or computer:",
        "1. At myanimelist.net/apiconfig create an API client (App Type: other,",
        "   redirect URL http://localhost/) and enter its Client ID here",
        "   (for App Type web enter <Client ID>:<Client Secret>).",
        "2. Open the login URL shown (scan the QR code, or open",
        "   it on a computer) and approve access.",
        "3. The browser then opens http://localhost/?code=... (the page itself fails",
        "   to load; that is expected). Copy that whole address and save it as",
        "   mangalibrary-mal-token.txt in .adds/koreader/settings over USB, then",
        "   Import. The code is valid for a few minutes only.",
    }, "\n"),
}

local API = "https://api.myanimelist.net/v2"
local OAUTH = "https://myanimelist.net/v1/oauth2"
local SEARCH_FIELDS = "id,title,alternative_titles,synopsis,num_chapters,main_picture,status,media_type,start_date"

local TO_API = { reading = "reading", completed = "completed", on_hold = "on_hold",
    dropped = "dropped", plan_to_read = "plan_to_read", rereading = "reading" }
local FROM_API = { reading = "reading", completed = "completed", on_hold = "on_hold",
    dropped = "dropped", plan_to_read = "plan_to_read" }

function T.scoreFormat() return T.score_format end

local function client_id(cfg)
    local id = C.client_credentials(cfg)
    if not id or not id:match("^[%w%-]+$") or #id < 8 or #id > 128 then
        C.fail(T.name, "enter the Client ID of your MyAnimeList API client first")
    end
    return id
end

local function manga_id(remote_id)
    local id = C.int(remote_id)
    if not id or id < 1 or id ~= C.num(remote_id) then C.fail(T.name, "invalid MyAnimeList manga ID") end
    return id
end

-- ------------------------------------------------------------------ auth --
function T.isLoggedIn(creds)
    return type(creds) == "table" and type(creds.token) == "string" and creds.token ~= ""
end

local function token_request(http, cfg, fields)
    fields.client_id = client_id(cfg)
    local _, secret = C.client_credentials(cfg)
    if secret then fields.client_secret = secret end
    local data = C.call(http, { name = T.name, url = OAUTH .. "/token", method = "POST", form = fields,
        user_agent = false })
    if type(data) ~= "table" or not C.str(data.access_token) then C.fail(T.name, "login was not confirmed") end
    return data
end

local function apply_tokens(creds, data)
    creds.token = data.access_token
    creds.refresh_token = C.str(data.refresh_token) or creds.refresh_token
    creds.expires = C.now() + (C.int(data.expires_in) or 2678400)
end

-- Stores a PKCE verifier and state in `cfg` (the tracker's settings table),
-- which the caller must save before showing the URL. A verifier younger than
-- an hour for the same client is reused, so rebuilding the login screen (or a
-- KOReader restart after a USB session) keeps the URL the user already opened.
T.PKCE_TTL = 3600
function T.loginUrl(cfg)
    local id = client_id(cfg)
    local fresh = C.str(cfg.pkce_verifier) and cfg.pkce_client == id
        and C.num(cfg.pkce_created) and C.now() - cfg.pkce_created < T.PKCE_TTL
    if not fresh then
        cfg.pkce_verifier = C.random_string(64)
        cfg.pkce_state = C.random_string(16)
        cfg.pkce_created = C.now()
        cfg.pkce_client = id
    end
    local params = { response_type = "code", client_id = id,
        code_challenge = cfg.pkce_verifier, code_challenge_method = "plain", state = cfg.pkce_state }
    if C.str(cfg.redirect_uri) then params.redirect_uri = cfg.redirect_uri end
    return OAUTH .. "/authorize?" .. C.query(params)
end

-- input: the authorization code, or the whole redirect URL containing ?code=.
function T.login(http, cfg, input)
    local verifier = type(cfg) == "table" and C.str(cfg.pkce_verifier)
        or (type(input) == "table" and C.str(input.verifier))
    if not verifier then
        C.fail(T.name, "open the login URL first (it creates a one-time verifier)")
    end
    input = C.input_text(input, "code", "token")
    local code = C.url_param(input, "code") or C.trim(input)
    if type(code) ~= "string" or #code < 10 or #code > 8192 or not code:match("^[%w%-%._~/+=]+$") then
        C.fail(T.name, "paste the code or the whole redirect address from the browser")
    end
    local state = C.url_param(input, "state")
    if state and cfg.pkce_state and state ~= cfg.pkce_state then
        C.fail(T.name, "this code belongs to an older login attempt; open the new login URL")
    end
    local fields = { grant_type = "authorization_code", code = code, code_verifier = verifier }
    if C.str(cfg.redirect_uri) then fields.redirect_uri = cfg.redirect_uri end
    local data = token_request(http, cfg, fields)
    local creds = C.keep(cfg, { "client_id", "client_secret", "redirect_uri" })
    apply_tokens(creds, data)
    local user = C.call(http, { name = T.name, url = API .. "/users/@me", user_agent = false,
        headers = { Authorization = "Bearer " .. creds.token } })
    creds.username = type(user) == "table" and C.str(user.name) or nil
    creds.user_id = type(user) == "table" and C.int(user.id) or nil
    -- One-time PKCE values are consumed: clear them from the settings table too.
    cfg.pkce_verifier, cfg.pkce_state, cfg.pkce_created, cfg.pkce_client = nil, nil, nil, nil
    return creds
end

-- Phone login (trackers/relay.lua): the relay exchanged the code with its own
-- registered client and hands over the tokens plus that client's id, which
-- renewing the token needs (MAL "other" apps have no secret).
function T.loginWithTokens(http, data)
    if type(data) ~= "table" or not C.str(data.access_token) then C.fail(T.name, "login was not confirmed") end
    -- Without client_id the server renews it (relay_refresh, see Relay.finish).
    local creds = { client_id = C.str(data.client_id) and client_id({ client_id = data.client_id }) or nil, via_relay = true }
    if not creds.client_id and data.relay_refresh ~= true then client_id({}) end  -- fails: cannot renew
    apply_tokens(creds, data)
    local user = C.call(http, { name = T.name, url = API .. "/users/@me", user_agent = false,
        headers = { Authorization = "Bearer " .. creds.token } })
    creds.username = type(user) == "table" and C.str(user.name) or nil
    creds.user_id = type(user) == "table" and C.int(user.id) or nil
    return creds
end

function T.refresh(http, creds)
    if C.str(creds.relay_url) then
        -- Phone login with a server app that has a secret ("web" type).
        return dofile(HERE .. "relay.lua").renew(http, T, creds, apply_tokens)
    end
    if not C.str(creds.refresh_token) then C.fail(T.name, "login expired; log in again") end
    local ok, data = pcall(token_request, http, creds,
        { grant_type = "refresh_token", refresh_token = creds.refresh_token })
    if not ok then
        local code = C.err_code(data)
        if code == 400 or code == 401 then
            creds.token, creds.refresh_token, creds.expires = nil, nil, nil
            C.fail(T.name, "login expired; log in again")
        end
        error(data, 0)
    end
    apply_tokens(creds, data)
    return creds
end

-- Authenticated request (falls back to the client-ID header for public reads).
-- Mihon notes MAL blocks custom User-Agents, so MAL keeps http.lua's default.
local function api(http, creds, opts)
    opts.name, opts.user_agent = T.name, false
    if T.isLoggedIn(creds) then
        return C.with_auth(T, http, creds, function()
            local o = {}
            for k, v in pairs(opts) do o[k] = v end
            o.headers = { Authorization = "Bearer " .. creds.token }
            return C.call(http, o)
        end)
    end
    if opts.public then
        opts.headers = { ["X-MAL-CLIENT-ID"] = client_id(creds) }
        return C.call(http, opts)
    end
    C.fail(T.name, "not logged in")
end

-- ---------------------------------------------------------------- search --
local function to_result(m)
    local id = C.int(m.id)
    if not id then return nil end
    local pic = C.val(m.main_picture)
    local media_type = C.str(m.media_type)
    return {
        remote_id = id,
        title = C.str(m.title) or tostring(id),
        cover_url = type(pic) == "table" and (C.str(pic.large) or C.str(pic.medium)) or nil,
        total_chapters = C.total(m.num_chapters),
        publishing_status = C.str(m.status) and (m.status:gsub("_", " ")) or nil,
        start_year = C.year(m.start_date),
        format = media_type and (media_type:gsub("_", " ")) or nil,
        summary = C.strip_html(m.synopsis),
        url = "https://myanimelist.net/manga/" .. id,
    }
end
T.parseManga = to_result

-- Works logged out too when a client ID is configured (X-MAL-CLIENT-ID).
function T.search(http, creds, query)
    query = C.check_query(T.name, query)
    local id = C.id_query(query)
    if id and tonumber(id) then
        local m = api(http, creds, { public = true,
            url = API .. "/manga/" .. manga_id(tonumber(id)) .. "?fields=" .. C.escape(SEARCH_FIELDS) })
        return type(m) == "table" and { to_result(m) } or {}
    end
    -- MAL answers 400 for queries longer than 64 characters.
    local q = query:sub(1, 64)
    local data = api(http, creds, { public = true, url = API .. "/manga?" .. C.query({
        q = q, limit = 25, nsfw = "true", fields = SEARCH_FIELDS }) })
    if type(data) ~= "table" or type(C.val(data.data)) ~= "table" then
        C.fail(T.name, "invalid search response")
    end
    local results = {}
    for _, item in ipairs(data.data) do
        local node = type(item) == "table" and C.val(item.node)
        if type(node) == "table" and not (C.str(node.media_type) or ""):find("novel", 1, true) then
            results[#results + 1] = to_result(node)
        end
    end
    return results
end

function T.url(remote_id) return "https://myanimelist.net/manga/" .. C.idstr(remote_id) end

-- ----------------------------------------------------------- list entry --
local function to_state(ls, total)
    local rereading = ls.is_rereading == true
    local status = rereading and "rereading" or FROM_API[C.str(ls.status) or ""] or "reading"
    local score = C.int(ls.score) or 0
    return {
        status = status,
        progress = C.int(ls.num_chapters_read) or 0,
        score = score,
        total_chapters = total,
        start_date = C.str(ls.start_date) and C.valid_date(ls.start_date) and ls.start_date or nil,
        finish_date = C.str(ls.finish_date) and C.valid_date(ls.finish_date) and ls.finish_date or nil,
    }
end
T.parseListStatus = to_state

function T.get(http, creds, remote_id)
    local id = manga_id(remote_id)
    local data = api(http, creds, { url = API .. "/manga/" .. id .. "?fields="
        .. C.escape("num_chapters,my_list_status{start_date,finish_date}") })
    if type(data) ~= "table" then C.fail(T.name, "invalid response") end
    local total = C.total(data.num_chapters)
    local ls = C.val(data.my_list_status)
    if type(ls) ~= "table" then return nil, { total_chapters = total } end
    return to_state(ls, total)
end

-- PUT /manga/{id}/my_list_status creates or updates; omitted fields are kept.
function T.update(http, creds, remote_id, changes, current)
    local id = manga_id(remote_id)
    changes = changes or {}
    local score = C.check_score(T.name, T.score_format, changes.score)
    local status = changes.status
    if status ~= nil and not TO_API[status] then C.fail(T.name, "unsupported status " .. tostring(status)) end
    local progress = changes.progress
    if progress ~= nil and (C.int(progress) ~= progress or progress < 0) then
        C.fail(T.name, "progress must be a whole number")
    end
    C.check_date(T.name, "start_date", changes.start_date)
    C.check_date(T.name, "finish_date", changes.finish_date)
    local total = current and current.total_chapters or nil
    -- current: nil = unknown (read first), false = known absent, table = state.
    if current == false then current = nil
    elseif current == nil then
        local info
        current, info = T.get(http, creds, id)
        total = (current and current.total_chapters) or (info and info.total_chapters)
    end
    if current == nil and status == nil then
        status = (progress or 0) > 0 and "reading" or "plan_to_read"
    end
    local form = {}
    if status ~= nil then
        form.status = TO_API[status]
        form.is_rereading = status == "rereading" and "true" or "false"
    end
    if progress ~= nil then form.num_chapters_read = progress end
    if score ~= nil then form.score = math.floor(score) end
    if changes.start_date ~= nil then form.start_date = changes.start_date or "" end
    if changes.finish_date ~= nil then form.finish_date = changes.finish_date or "" end
    if next(form) == nil then return current end
    local data, code, raw = api(http, creds, { method = "PUT", form = form, ok_codes = { 200, 400 },
        url = API .. "/manga/" .. id .. "/my_list_status" })
    if code == 400 then
        if type(raw) == "string" and raw:find("invalid_content", 1, true) then
            C.fail(T.name, "this title is waiting for approval and cannot be added yet")
        end
        C.fail(T.name, "update rejected (HTTP 400)")
    end
    if type(data) ~= "table" then C.fail(T.name, "update was not confirmed") end
    local state = to_state(data, total)
    if progress ~= nil and state.progress ~= progress then
        C.fail(T.name, "did not confirm the requested progress; refresh before retrying")
    end
    return state
end

function T.remove(http, creds, remote_id)
    local id = manga_id(remote_id)
    api(http, creds, { method = "DELETE", url = API .. "/manga/" .. id .. "/my_list_status",
        ok_codes = { 200, 204, 404 }, raw = true })
    return true
end

return T
