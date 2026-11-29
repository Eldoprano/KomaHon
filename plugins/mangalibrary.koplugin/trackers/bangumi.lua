-- Bangumi (bgm.tv) tracker (optional), API v0. Login with a personal access
-- token created at next.bgm.tv/demo/access-token (no app registration
-- needed). Collection types as in Mihon: 1 wish, 2 done, 3 doing, 4 on hold,
-- 5 dropped; chapter progress is `ep_status`; score 0-10. No remove endpoint.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local T = {
    id = "bangumi",
    name = "Bangumi",
    site = "https://bgm.tv",
    login_kind = "token_paste",
    supports = { dates = false, remove = false, rereading = false, score = true },
    statuses = C.statuses({ "reading", "completed", "on_hold", "dropped", "plan_to_read" }),
    score_format = C.points(10, 1),
    login_help = table.concat({
        "On a phone or computer, sign in to bgm.tv, open next.bgm.tv/demo/access-token,",
        "create a personal access token (choose the longest validity), then paste it here",
        "or save it as mangalibrary-bangumi-token.txt in .adds/koreader/settings and Import.",
    }, "\n"),
}

local API = "https://api.bgm.tv"
local TO_API = { plan_to_read = 1, completed = 2, reading = 3, on_hold = 4, dropped = 5 }
local FROM_API = {}
for k, v in pairs(TO_API) do FROM_API[v] = k end

function T.scoreFormat() return T.score_format end
function T.loginUrl() return "https://next.bgm.tv/demo/access-token" end

local function subject_id(remote_id)
    local id = C.int(remote_id)
    if not id or id < 1 or id ~= C.num(remote_id) then C.fail(T.name, "invalid Bangumi subject ID") end
    return id
end

function T.isLoggedIn(creds)
    return type(creds) == "table" and type(creds.token) == "string" and creds.token ~= ""
end

local function api(http, creds, opts)
    opts.name = T.name
    if opts.auth ~= false then
        if not T.isLoggedIn(creds) then C.fail(T.name, "not logged in") end
        if C.str(creds.refresh_token) and C.str(creds.relay_url) then
            -- Phone login: renewed through the relay when near expiry or on 401.
            return C.with_auth(T, http, creds, function()
                local o = {}
                for k, v in pairs(opts) do o[k] = v end
                o.headers = { Authorization = "Bearer " .. creds.token }
                return C.call(http, o)
            end)
        end
        if creds.expires and C.now() >= creds.expires then C.fail(T.name, "access token expired; create a new one") end
        opts.headers = { Authorization = "Bearer " .. creds.token }
    end
    return C.call(http, opts)
end

local function apply_tokens(creds, data)
    if type(data) ~= "table" or not C.str(data.access_token) then C.fail(T.name, "login was not confirmed") end
    creds.token = data.access_token
    creds.refresh_token = C.str(data.refresh_token) or creds.refresh_token
    creds.expires = (C.int(data.created_at) or C.now()) + (C.int(data.expires_in) or 7 * 86400)
end

-- Phone login (trackers/relay.lua): an OAuth token of the relay's Bangumi
-- app (a week long), renewed through the relay with the app's secret.
function T.refresh(http, creds)
    if not C.str(creds.relay_url) then C.fail(T.name, "access token expired; create a new one") end
    return dofile(HERE .. "relay.lua").renew(http, T, creds, apply_tokens)
end

function T.loginWithTokens(http, data)
    local creds = {}
    apply_tokens(creds, data)
    local me = api(http, creds, { url = API .. "/v0/me" })
    if type(me) ~= "table" or not C.str(me.username) then C.fail(T.name, "invalid account response") end
    creds.username = C.str(me.username)
    creds.user_id = C.int(me.id)
    creds.nickname = C.str(me.nickname)
    return creds
end

function T.login(http, cfg, input)
    local token = C.trim(C.input_text(input, "token", "code"))
    if type(token) == "string" then token = token:gsub("^[Bb]earer%s+", "") end
    if type(token) ~= "string" or #token < 16 or #token > 4096 or not token:match("^[%w_%-%.]+$") then
        C.fail(T.name, "paste only the access token")
    end
    local creds = { token = token }
    local me = api(http, creds, { url = API .. "/v0/me" })
    if type(me) ~= "table" or not C.str(me.username) then C.fail(T.name, "invalid account response") end
    creds.username = C.str(me.username)
    creds.user_id = C.int(me.id)
    creds.nickname = C.str(me.nickname)
    return creds
end

-- ---------------------------------------------------------------- search --
local function to_result(s)
    local id = C.int(s.id)
    if not id then return nil end
    local images = C.val(s.images)
    local name, cn = C.str(s.name), C.str(s.name_cn)
    local summary = C.strip_html(s.summary)
    if cn and name and cn ~= name then summary = name .. (summary and ("\n" .. summary) or "") end
    return {
        remote_id = id,
        title = cn or name or tostring(id),
        cover_url = type(images) == "table" and (C.str(images.common) or C.str(images.large)) or C.str(s.image),
        total_chapters = C.total(s.eps),
        publishing_status = nil,
        start_year = C.year(s.date),
        format = C.str(s.platform),
        summary = summary,
        url = T.url(id),
    }
end
T.parseSubject = to_result

local function is_manga(s) return C.isnull(s.platform) or s.platform == "漫画" end

function T.search(http, creds, query)
    query = C.check_query(T.name, query)
    local auth = T.isLoggedIn(creds)
    local id = C.id_query(query)
    if id and tonumber(id) then
        local data, code = api(http, creds, { auth = auth, url = API .. "/v0/subjects/" .. subject_id(tonumber(id)),
            ok_codes = { 200, 404 } })
        if code == 404 or type(data) ~= "table" or not is_manga(data) then return {} end
        return { to_result(data) }
    end
    local data = api(http, creds, { auth = auth, url = API .. "/v0/search/subjects?limit=20", method = "POST",
        json = { keyword = query, sort = "match", filter = { type = { 1 } } } })
    local list = type(data) == "table" and C.val(data.data)
    if type(list) ~= "table" then C.fail(T.name, "invalid search response") end
    local results = {}
    for _, s in ipairs(list) do
        if type(s) == "table" and is_manga(s) then results[#results + 1] = to_result(s) end
    end
    return results
end

function T.url(remote_id) return "https://bgm.tv/subject/" .. C.idstr(remote_id) end

-- ----------------------------------------------------------- list entry --
function T.get(http, creds, remote_id)
    local id = subject_id(remote_id)
    if not T.isLoggedIn(creds) or not C.str(creds.username) then C.fail(T.name, "not logged in") end
    local data, code = api(http, creds, { url = API .. "/v0/users/" .. C.escape(creds.username)
        .. "/collections/" .. id, ok_codes = { 200, 404 } })
    if code == 404 then return nil, {} end
    if type(data) ~= "table" then C.fail(T.name, "invalid collection response") end
    local subject = C.val(data.subject)
    return {
        status = FROM_API[C.int(data.type) or 0] or "reading",
        progress = C.int(data.ep_status) or 0,
        score = C.int(data.rate) or 0,
        total_chapters = type(subject) == "table" and C.total(subject.eps) or nil,
    }
end

function T.update(http, creds, remote_id, changes, current)
    local id = subject_id(remote_id)
    changes = changes or {}
    local score = C.check_score(T.name, T.score_format, changes.score)
    local status = changes.status
    if status ~= nil and not TO_API[status] then C.fail(T.name, "unsupported status " .. tostring(status)) end
    local progress = changes.progress
    if progress ~= nil and (C.int(progress) ~= progress or progress < 0) then
        C.fail(T.name, "progress must be a whole number")
    end
    -- current: nil = unknown (read first), false = known absent, table = state.
    if current == false then current = nil elseif current == nil then current = T.get(http, creds, id) end
    local body = {}
    if status ~= nil then body.type = TO_API[status] end
    if progress ~= nil then body.ep_status = progress end
    if score ~= nil then body.rate = math.floor(score) end
    local state = {}
    for k, v in pairs(current or {}) do state[k] = v end
    local url = API .. "/v0/users/-/collections/" .. id
    if current == nil then
        status = status or ((progress or 0) > 0 and "reading" or "plan_to_read")
        body.type = TO_API[status]
        api(http, creds, { url = url, method = "POST", json = body, raw = true, ok_codes = { 200, 202, 204 } })
        state.progress, state.score = 0, 0
    elseif next(body) then
        api(http, creds, { url = url, method = "PATCH", json = body, raw = true, ok_codes = { 200, 202, 204 } })
    end
    state.status = status or state.status
    if progress ~= nil then state.progress = progress end
    if score ~= nil then state.score = score end
    return state
end

return T
