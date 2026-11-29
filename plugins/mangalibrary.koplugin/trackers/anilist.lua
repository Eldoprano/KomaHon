-- AniList tracker (GraphQL, implicit-grant token pasted by the user).
-- Mirrors Mihon's data/track/anilist: statuses, POINT_100 raw scores converted
-- to the user's scoreFormat, fuzzy start/finish dates, SaveMediaListEntry.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local T = {
    id = "anilist",
    name = "AniList",
    site = "https://anilist.co",
    login_kind = "token_paste",
    needs_client_id = true,
    supports = { dates = true, remove = true, rereading = true, score = true },
    statuses = C.statuses({ "reading", "completed", "on_hold", "dropped", "plan_to_read", "rereading" }),
    login_help = table.concat({
        "One-time setup on a phone or computer:",
        "1. Open anilist.co/settings/developer, create a client with redirect URL",
        "   https://anilist.co/api/v2/oauth/pin and enter its client ID here.",
        "2. Open the login URL shown (or scan its QR code), approve, and copy the token",
        "   shown on the AniList PIN page.",
        "3. Paste the token here, or save it as mangalibrary-anilist-token.txt in",
        "   .adds/koreader/settings over USB and choose Import.",
        "Tokens last one year; repeat when AniList asks you to log in again.",
    }, "\n"),
}

local ENDPOINT = "https://graphql.anilist.co"
local TO_API = { reading = "CURRENT", completed = "COMPLETED", on_hold = "PAUSED",
    dropped = "DROPPED", plan_to_read = "PLANNING", rereading = "REPEATING" }
local FROM_API = {}
for k, v in pairs(TO_API) do FROM_API[v] = k end
T.STATUS_TO_API, T.STATUS_FROM_API = TO_API, FROM_API

-- -------------------------------------------------------------- scores --
-- AniList stores scores as POINT_100 raw values; the UI shows the user's format.
local FORMATS = {
    POINT_100 = C.points(100, 1),
    POINT_10_DECIMAL = C.points(10, 0.1),
    POINT_10 = C.points(10, 1),
    POINT_5 = C.points(5, 1, " ★"),
    POINT_3 = C.choice({ { value = 0, label = "-" }, { value = 1, label = ":(" },
        { value = 2, label = ":|" }, { value = 3, label = ":)" } }, 1),
}
T.SCORE_FORMATS = FORMATS

function T.scoreFormat(creds)
    return FORMATS[creds and creds.score_format or ""] or FORMATS.POINT_10_DECIMAL
end
-- Depends on the user's AniList setting: a function(creds) -> format table
-- (POINT_10_DECIMAL, Mihon's default, without creds).
T.score_format = T.scoreFormat

-- user score → raw 0..100 (Mihon indexToScore)
function T.toRaw(kind, v)
    v = v or 0
    if v == 0 then return 0 end
    if kind == "POINT_100" then return math.floor(v + 0.5)
    elseif kind == "POINT_10" then return math.floor(v + 0.5) * 10
    elseif kind == "POINT_5" then return math.floor(v + 0.5) * 20 - 10
    elseif kind == "POINT_3" then return math.floor(v + 0.5) * 25 + 10
    end
    return math.floor(v * 10 + 0.5) -- POINT_10_DECIMAL
end
-- raw 0..100 → user score (Mihon displayScore / toApiScore)
function T.fromRaw(kind, raw)
    raw = C.num(raw) or 0
    if raw <= 0 then return 0 end
    if kind == "POINT_100" then return math.floor(raw + 0.5)
    elseif kind == "POINT_10" then return math.floor(raw / 10)
    elseif kind == "POINT_5" then return math.floor((raw + 10) / 20)
    elseif kind == "POINT_3" then
        if raw <= 35 then return 1 elseif raw <= 60 then return 2 end
        return 3
    end
    return math.floor(raw + 0.5) / 10
end

local function score_kind(creds)
    local k = creds and creds.score_format
    if FORMATS[k or ""] then return k end
    return "POINT_10_DECIMAL"
end

-- ------------------------------------------------------------- transport --
local function gql(http, query, variables, token)
    local headers = {}
    if token then
        if type(token) ~= "string" or token == "" or token:find("[%s%c]") then
            C.fail(T.name, "invalid access token; log in again")
        end
        headers.Authorization = "Bearer " .. token
    end
    local body = { query = query }
    if variables and next(variables) then body.variables = variables end
    -- AniList reports GraphQL errors with 4xx codes and a JSON body; read it to
    -- classify the failure, but never echo server text (it may reflect input).
    local data, code = C.call(http, { name = T.name, url = ENDPOINT, method = "POST",
        json = body, headers = headers, ok_codes = { 200, 400, 401, 404 } })
    if type(data) ~= "table" then C.fail(T.name, "invalid response (HTTP " .. code .. ")") end
    if type(data.errors) == "table" and next(data.errors) then
        local first = type(data.errors[1]) == "table" and data.errors[1] or {}
        local status = C.int(first.status) or code
        local message = (C.str(first.message) or ""):lower()
        if status == 401 or message:find("invalid token", 1, true) or message:find("unauthorized", 1, true) then
            C.fail(T.name, "access token rejected (log in again)")
        end
        if status == 404 or message:find("not found", 1, true) then C.fail(T.name, "manga not found") end
        if status == 429 then C.fail(T.name, "rate limited; retry later") end
        C.fail(T.name, "request rejected (HTTP " .. code .. "); check the selected manga or retry later")
    end
    if code ~= 200 then C.fail(T.name, "HTTP " .. code .. " from graphql.anilist.co") end
    if type(data.data) ~= "table" then C.fail(T.name, "missing response data") end
    return data.data
end

local function auth(creds)
    if type(creds) ~= "table" or type(creds.token) ~= "string" or creds.token == "" then
        C.fail(T.name, "not logged in")
    end
    if creds.expires and C.now() >= creds.expires then
        C.fail(T.name, "access token expired; log in again")
    end
    return creds.token
end

local function media_id(remote_id)
    local id = C.int(remote_id)
    if not id or id < 1 or id > 2147483647 or id ~= C.num(remote_id) then
        C.fail(T.name, "invalid AniList manga ID")
    end
    return id
end

-- ----------------------------------------------------------------- login --
function T.isLoggedIn(creds)
    return type(creds) == "table" and type(creds.token) == "string" and creds.token ~= ""
end

function T.loginUrl(cfg)
    local client_id = C.client_credentials(cfg)
    if not client_id or not client_id:match("^%d+$") then
        C.fail(T.name, "enter the numeric client ID of your AniList API client first")
    end
    return "https://anilist.co/api/v2/oauth/authorize?client_id=" .. client_id .. "&response_type=token"
end

-- input: the token from the PIN page, or a full redirect URL with #access_token=.
function T.login(http, cfg, input)
    input = C.input_text(input, "token", "code")
    local token = C.url_param(input, "access_token") or C.trim(input)
    if type(token) == "string" then token = token:gsub("^[Bb]earer%s+", "") end
    if type(token) ~= "string" or #token < 20 or #token > 8192 or not token:match("^[%w_%-%.]+$") then
        C.fail(T.name, "paste only the access token from the AniList PIN page")
    end
    local data = gql(http, "query { Viewer { id name mediaListOptions { scoreFormat } } }", nil, token)
    local viewer = data.Viewer
    if type(viewer) ~= "table" or not C.int(viewer.id) then C.fail(T.name, "invalid account response") end
    local creds = C.keep(cfg, { "client_id" })
    creds.token = token
    creds.expires = C.jwt_exp(token) or (C.now() + 365 * 86400)
    creds.user_id = C.int(viewer.id)
    creds.username = C.str(viewer.name)
    local opts = C.val(viewer.mediaListOptions)
    local fmt = type(opts) == "table" and C.str(opts.scoreFormat)
    creds.score_format = FORMATS[fmt or ""] and fmt or "POINT_10_DECIMAL"
    return creds
end

-- Re-read the user's score format (call after the user changes it on AniList).
function T.refreshUser(http, creds)
    local data = gql(http, "query { Viewer { id name mediaListOptions { scoreFormat } } }", nil, auth(creds))
    local viewer = data.Viewer or {}
    local opts = C.val(viewer.mediaListOptions)
    local fmt = type(opts) == "table" and C.str(opts.scoreFormat)
    if FORMATS[fmt or ""] then creds.score_format = fmt end
    creds.username = C.str(viewer.name) or creds.username
    return creds
end

-- ---------------------------------------------------------------- search --
local MEDIA_FIELDS = [[
    id siteUrl title { userPreferred english romaji native } coverImage { large medium }
    format countryOfOrigin status chapters description(asHtml: false)
    startDate { year month day }
]]

local function format_label(m)
    local f = C.str(m.format)
    if not f then return "Manga" end
    if f ~= "MANGA" then return (f:gsub("_", "-")) end
    local c = C.str(m.countryOfOrigin)
    if c == "KR" then return "Manhwa" elseif c == "CN" or c == "TW" then return "Manhua" end
    return "Manga"
end

local function to_result(m)
    local id = C.int(m.id)
    if not id then return nil end
    local title
    if type(m.title) == "table" then
        title = C.str(m.title.userPreferred) or C.str(m.title.english)
            or C.str(m.title.romaji) or C.str(m.title.native)
    end
    local cover = type(m.coverImage) == "table" and (C.str(m.coverImage.large) or C.str(m.coverImage.medium))
    return {
        remote_id = id,
        title = title or tostring(id),
        cover_url = cover or nil,
        total_chapters = C.total(m.chapters),
        publishing_status = C.str(m.status),
        start_year = type(m.startDate) == "table" and C.int(m.startDate.year) or nil,
        format = format_label(m),
        summary = C.strip_html(m.description),
        url = C.str(m.siteUrl) or ("https://anilist.co/manga/" .. id),
    }
end
T.parseMedia = to_result

function T.search(http, creds, query)
    query = C.check_query(T.name, query)
    local token = T.isLoggedIn(creds) and creds.token or nil
    local id = C.id_query(query)
    local data
    if id and tonumber(id) then
        data = gql(http, "query ($id: Int) { Page(perPage: 1) { media(id: $id, type: MANGA) {"
            .. MEDIA_FIELDS .. "} } }", { id = media_id(tonumber(id)) }, token)
    else
        data = gql(http, "query ($search: String) { Page(perPage: 25) { media(search: $search, type: MANGA, format_not_in: [NOVEL]) {"
            .. MEDIA_FIELDS .. "} } }", { search = query }, token)
    end
    local media = type(data.Page) == "table" and C.val(data.Page.media)
    if type(media) ~= "table" then C.fail(T.name, "invalid search response") end
    local results = {}
    for _, m in ipairs(media) do
        if type(m) == "table" then results[#results + 1] = to_result(m) end
    end
    return results
end

function T.url(remote_id) return "https://anilist.co/manga/" .. C.idstr(remote_id) end

-- ----------------------------------------------------------- list entry --
local ENTRY_FIELDS = [[
    id status progress score(format: POINT_100)
    startedAt { year month day } completedAt { year month day }
]]

local function to_state(entry, kind, total)
    local status = FROM_API[C.str(entry.status) or ""]
    if not status then C.fail(T.name, "unknown list status") end
    return {
        library_id = C.int(entry.id),
        status = status,
        progress = C.int(entry.progress) or 0,
        score = T.fromRaw(kind, entry.score),
        total_chapters = total,
        start_date = C.fuzzy_to_date(C.val(entry.startedAt)),
        finish_date = C.fuzzy_to_date(C.val(entry.completedAt)),
    }
end

-- Returns the list state, or nil (plus media info) when not on the user's list.
function T.get(http, creds, remote_id)
    local id = media_id(remote_id)
    local data = gql(http, "query ($id: Int) { Media(id: $id, type: MANGA) { id chapters mediaListEntry {"
        .. ENTRY_FIELDS .. "} } }", { id = id }, auth(creds))
    local media = C.val(data.Media)
    if type(media) ~= "table" or C.int(media.id) ~= id then C.fail(T.name, "manga not found") end
    local total = C.total(media.chapters)
    local entry = C.val(media.mediaListEntry)
    if type(entry) ~= "table" then return nil, { total_chapters = total } end
    return to_state(entry, score_kind(creds), total)
end

local function fuzzy(date)
    if date == false then return { year = C.NULL, month = C.NULL, day = C.NULL } end
    local y, m, d = date:match("^(%d+)%-(%d+)%-(%d+)$")
    return { year = tonumber(y), month = tonumber(m), day = tonumber(d) }
end

-- changes: status, progress, score (user format), start_date, finish_date
-- (YYYY-MM-DD or false to clear). Adds the manga when missing. Pass `current`
-- (from T.get) to skip the read-before-write.
function T.update(http, creds, remote_id, changes, current)
    local id = media_id(remote_id)
    local token = auth(creds)
    changes = changes or {}
    local kind = score_kind(creds)
    local fmt = T.scoreFormat(creds)
    local score = C.check_score(T.name, fmt, changes.score)
    local status = changes.status
    if status ~= nil and not TO_API[status] then C.fail(T.name, "unsupported status " .. tostring(status)) end
    local progress = changes.progress
    if progress ~= nil and (C.int(progress) ~= progress or progress < 0) then
        C.fail(T.name, "progress must be a whole number")
    end
    C.check_date(T.name, "start_date", changes.start_date)
    C.check_date(T.name, "finish_date", changes.finish_date)
    local total
    -- current: nil = unknown (read first), false = known absent, table = state.
    if current == false then current = nil
    elseif current == nil then
        local info
        current, info = T.get(http, creds, id)
        total = info and info.total_chapters
    end
    if current == nil and status == nil then
        status = (progress or 0) > 0 and "reading" or "plan_to_read"
    end
    local vars, decl, args = {}, {}, {}
    local function add(name, typ, value)
        vars[name] = value
        decl[#decl + 1] = "$" .. name .. ": " .. typ
        args[#args + 1] = name .. ": $" .. name
    end
    if current and current.library_id then add("id", "Int", current.library_id)
    else add("mediaId", "Int", id) end
    if status ~= nil then add("status", "MediaListStatus", TO_API[status]) end
    if progress ~= nil then add("progress", "Int", progress) end
    if score ~= nil then add("scoreRaw", "Int", T.toRaw(kind, score)) end
    if changes.start_date ~= nil then add("startedAt", "FuzzyDateInput", fuzzy(changes.start_date)) end
    if changes.finish_date ~= nil then add("completedAt", "FuzzyDateInput", fuzzy(changes.finish_date)) end
    local query = "mutation (" .. table.concat(decl, ", ") .. ") { SaveMediaListEntry("
        .. table.concat(args, ", ") .. ") {" .. ENTRY_FIELDS .. " media { chapters } } }"
    local entry = gql(http, query, vars, token).SaveMediaListEntry
    if type(entry) ~= "table" then C.fail(T.name, "update was not confirmed") end
    local media = C.val(entry.media)
    local state = to_state(entry, kind, type(media) == "table" and C.total(media.chapters)
        or total or (current and current.total_chapters))
    if progress ~= nil and state.progress ~= progress then
        C.fail(T.name, "did not confirm the requested progress; refresh before retrying")
    end
    return state
end

function T.remove(http, creds, remote_id)
    local current = T.get(http, creds, remote_id)
    if not current then return true end
    local data = gql(http, "mutation ($id: Int) { DeleteMediaListEntry(id: $id) { deleted } }",
        { id = current.library_id }, auth(creds))
    local res = C.val(data.DeleteMediaListEntry)
    if type(res) ~= "table" or res.deleted ~= true then C.fail(T.name, "remove was not confirmed") end
    return true
end

return T
