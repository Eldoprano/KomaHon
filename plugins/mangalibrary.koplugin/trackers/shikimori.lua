-- Shikimori tracker (optional). Search/lookups use the public GraphQL API; list
-- writes use /api/v2/user_rates like Mihon. Login: OAuth authorization code with
-- the user's own Shikimori application and the out-of-band redirect, so the
-- code is shown on the page and short enough to type on the Kobo.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local T = {
    id = "shikimori",
    name = "Shikimori",
    site = "https://shikimori.io",
    login_kind = "oauth_code_paste",
    needs_client_id = true,
    needs_client_secret = true,
    supports = { dates = false, remove = true, rereading = true, score = true },
    statuses = C.statuses({ "reading", "completed", "on_hold", "dropped", "plan_to_read", "rereading" }),
    score_format = C.points(10, 1),
    login_help = table.concat({
        "One-time setup on a phone or computer:",
        "1. At shikimori.io/oauth/applications create an application with redirect URI",
        "   urn:ietf:wg:oauth:2.0:oob and scope user_rates; enter its Client ID and",
        "   Client Secret here (or both in the client ID field as <ID>:<Secret>).",
        "2. Open the login URL shown (or scan its QR code) and approve.",
        "3. Shikimori shows an authorization code: type or paste it here.",
    }, "\n"),
}

local BASE = "https://shikimori.io"
local REDIRECT = "urn:ietf:wg:oauth:2.0:oob"
local TO_API = { reading = "watching", completed = "completed", on_hold = "on_hold",
    dropped = "dropped", plan_to_read = "planned", rereading = "rewatching" }
local FROM_API = {}
for k, v in pairs(TO_API) do FROM_API[v] = k end

function T.scoreFormat() return T.score_format end

local function manga_id(remote_id)
    local id = C.int(remote_id)
    if not id or id < 1 or id ~= C.num(remote_id) then C.fail(T.name, "invalid Shikimori manga ID") end
    return id
end

local function app(cfg)
    local id, secret = C.client_credentials(cfg)
    if not id or not secret or id:find("[%s%c]") or secret:find("[%s%c]") then
        C.fail(T.name, "enter the Client ID and Client Secret of your Shikimori application first")
    end
    return id, secret
end

-- Shikimori asks API clients to identify themselves in User-Agent.
local function ua(creds)
    local name = creds and C.str(creds.app_name)
    if name and not name:find("[%c]") then return name end
    return C.USER_AGENT
end

function T.isLoggedIn(creds)
    return type(creds) == "table" and type(creds.token) == "string" and creds.token ~= ""
end

local function apply_tokens(creds, data)
    if type(data) ~= "table" or not C.str(data.access_token) then C.fail(T.name, "login was not confirmed") end
    creds.token = data.access_token
    creds.refresh_token = C.str(data.refresh_token) or creds.refresh_token
    creds.expires = (C.int(data.created_at) or C.now()) + (C.int(data.expires_in) or 86400)
end

local function token_request(http, cfg, fields)
    local id, secret = app(cfg)
    fields.client_id, fields.client_secret = id, secret
    local ok, data = pcall(C.call, http, { name = T.name, url = BASE .. "/oauth/token", method = "POST",
        form = fields, user_agent = ua(cfg) })
    if not ok then
        local code = C.err_code(data)
        if code == 400 or code == 401 then return nil, "rejected" end
        error(data, 0)
    end
    return data
end

function T.loginUrl(cfg)
    local id = app(cfg)
    return BASE .. "/oauth/authorize?" .. C.query({ client_id = id, redirect_uri = REDIRECT,
        response_type = "code", scope = "user_rates" })
end

local function gql(http, creds, query, variables)
    local headers = {}
    if T.isLoggedIn(creds) then headers.Authorization = "Bearer " .. creds.token end
    local data, code = C.call(http, { name = T.name, url = BASE .. "/api/graphql", method = "POST",
        json = { query = query, variables = variables }, headers = headers, user_agent = ua(creds),
        ok_codes = { 200, 400, 401 } })
    if code == 401 then C.fail(T.name, "HTTP 401 from shikimori.io (log in again)") end
    if type(data) ~= "table" then C.fail(T.name, "invalid response") end
    if type(data.errors) == "table" and next(data.errors) then
        C.fail(T.name, "request rejected (HTTP " .. code .. "); retry later")
    end
    if type(data.data) ~= "table" then C.fail(T.name, "missing response data") end
    return data.data
end

local function rest(http, creds, opts)
    opts.name, opts.user_agent = T.name, ua(creds)
    return C.with_auth(T, http, creds, function()
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.headers = { Authorization = "Bearer " .. creds.token }
        return C.call(http, o)
    end)
end

function T.login(http, cfg, input)
    input = C.input_text(input, "code", "token")
    local code = C.url_param(input, "code") or C.trim(input)
    if type(code) ~= "string" or #code < 8 or #code > 512 or not code:match("^[%w%-_]+$") then
        C.fail(T.name, "type the authorization code shown by Shikimori")
    end
    local data = token_request(http, cfg, { grant_type = "authorization_code", code = code, redirect_uri = REDIRECT })
    if not data then C.fail(T.name, "code rejected; open the login URL again for a new code") end
    local creds = C.keep(cfg, { "app_name" })
    creds.client_id, creds.client_secret = app(cfg)
    apply_tokens(creds, data)
    local me = gql(http, creds, "query { currentUser { id nickname } }", nil)
    local user = C.val(me.currentUser)
    if type(user) ~= "table" or not C.str(user.id) then C.fail(T.name, "invalid account response") end
    creds.user_id, creds.username = C.str(user.id), C.str(user.nickname)
    return creds
end

-- Phone login (trackers/relay.lua): the relay logged in with its own
-- Shikimori application; renewing needs that app's secret, so it goes
-- through the relay too (creds.relay_url). app_name is the User-Agent
-- Shikimori expects for that application.
function T.loginWithTokens(http, data)
    local creds = { app_name = C.str(data.app_name) }
    apply_tokens(creds, data)
    local me = gql(http, creds, "query { currentUser { id nickname } }", nil)
    local user = C.val(me.currentUser)
    if type(user) ~= "table" or not C.str(user.id) then C.fail(T.name, "invalid account response") end
    creds.user_id, creds.username = C.str(user.id), C.str(user.nickname)
    return creds
end

function T.refresh(http, creds)
    if C.str(creds.relay_url) then
        return dofile(HERE .. "relay.lua").renew(http, T, creds, apply_tokens)
    end
    if not C.str(creds.refresh_token) then C.fail(T.name, "login expired; log in again") end
    local data = token_request(http, creds, { grant_type = "refresh_token", refresh_token = creds.refresh_token })
    if not data then
        creds.token, creds.refresh_token, creds.expires = nil, nil, nil
        C.fail(T.name, "login expired; log in again")
    end
    apply_tokens(creds, data)
    return creds
end

-- ---------------------------------------------------------------- search --
local MANGA_FIELDS = [[ id name russian english chapters kind poster { mainUrl } url status
    airedOn { year date } description ]]
local KINDS = { manga = "Manga", manhwa = "Manhwa", manhua = "Manhua", one_shot = "Oneshot", doujin = "Doujin" }
local STATES = { anons = "Planned", ongoing = "Ongoing", released = "Released", paused = "Paused",
    discontinued = "Discontinued" }

local function to_result(m)
    local id = C.int(m.id)
    if not id then return nil end
    local poster, aired = C.val(m.poster), C.val(m.airedOn)
    return {
        remote_id = id,
        title = C.str(m.english) or C.str(m.name) or tostring(id),
        cover_url = type(poster) == "table" and C.str(poster.mainUrl) or nil,
        total_chapters = C.total(m.chapters),
        publishing_status = STATES[C.str(m.status) or ""],
        start_year = type(aired) == "table" and (C.int(aired.year) or C.year(aired.date)) or nil,
        format = KINDS[C.str(m.kind) or ""],
        summary = C.strip_html(m.description),
        url = C.str(m.url) or T.url(id),
    }
end
T.parseManga = to_result

function T.search(http, creds, query)
    query = C.check_query(T.name, query)
    local id = C.id_query(query)
    local data
    if id and tonumber(id) then
        data = gql(http, creds, "query ($ids: String) { mangas(ids: $ids, limit: 1, kind: \"!light_novel,!novel\") {"
            .. MANGA_FIELDS .. "} }", { ids = C.idstr(manga_id(tonumber(id))) })
    else
        data = gql(http, creds, "query ($search: String) { mangas(search: $search, limit: 20, kind: \"!light_novel,!novel\") {"
            .. MANGA_FIELDS .. "} }", { search = query })
    end
    local list = C.val(data.mangas)
    if type(list) ~= "table" then C.fail(T.name, "invalid search response") end
    local results = {}
    for _, m in ipairs(list) do
        if type(m) == "table" then results[#results + 1] = to_result(m) end
    end
    return results
end

function T.url(remote_id) return BASE .. "/mangas/" .. C.idstr(remote_id) end

-- ----------------------------------------------------------- list entry --
function T.get(http, creds, remote_id)
    local id = manga_id(remote_id)
    if not T.isLoggedIn(creds) then C.fail(T.name, "not logged in") end
    local data = C.with_auth(T, http, creds, function()
        return gql(http, creds, "query ($ids: String) { mangas(ids: $ids, limit: 1) { id chapters userRate { id chapters status score } } }",
            { ids = C.idstr(id) })
    end)
    local m = type(data.mangas) == "table" and data.mangas[1]
    if type(m) ~= "table" then C.fail(T.name, "manga not found") end
    local total = C.total(m.chapters)
    local rate = C.val(m.userRate)
    if type(rate) ~= "table" then return nil, { total_chapters = total } end
    return {
        library_id = C.int(rate.id),
        status = FROM_API[C.str(rate.status) or ""] or "reading",
        progress = C.int(rate.chapters) or 0,
        score = C.int(rate.score) or 0,
        total_chapters = total,
    }
end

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
    local total = current and current.total_chapters or nil
    -- current: nil = unknown (read first), false = known absent, table = state.
    if current == false then current = nil
    elseif current == nil then
        local info
        current, info = T.get(http, creds, id)
        total = (current and current.total_chapters) or (info and info.total_chapters)
    end
    local rate = {}
    if status ~= nil then rate.status = TO_API[status] end
    if progress ~= nil then rate.chapters = progress end
    if score ~= nil then rate.score = math.floor(score) end
    local data
    if current and current.library_id then
        if next(rate) == nil then return current end
        data = rest(http, creds, { url = BASE .. "/api/v2/user_rates/" .. C.idstr(current.library_id),
            method = "PUT", json = { user_rate = rate } })
    else
        status = status or ((progress or 0) > 0 and "reading" or "plan_to_read")
        rate.status = TO_API[status]
        rate.user_id, rate.target_id, rate.target_type = C.int(creds.user_id) or creds.user_id, id, "Manga"
        data = rest(http, creds, { url = BASE .. "/api/v2/user_rates", method = "POST", json = { user_rate = rate } })
    end
    if type(data) ~= "table" or not C.int(data.id) then C.fail(T.name, "update was not confirmed") end
    local state = {
        library_id = C.int(data.id),
        status = FROM_API[C.str(data.status) or ""] or status or (current and current.status),
        progress = C.int(data.chapters) or progress or (current and current.progress) or 0,
        score = C.int(data.score) or score or (current and current.score) or 0,
        total_chapters = total,
    }
    if progress ~= nil and state.progress ~= progress then
        C.fail(T.name, "did not confirm the requested progress; refresh before retrying")
    end
    return state
end

function T.remove(http, creds, remote_id)
    local current = T.get(http, creds, remote_id)
    if not current then return true end
    rest(http, creds, { url = BASE .. "/api/v2/user_rates/" .. C.idstr(current.library_id),
        method = "DELETE", ok_codes = { 200, 204, 404 }, raw = true })
    return true
end

return T
