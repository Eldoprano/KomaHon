-- Kitsu tracker (GraphQL API, OAuth password grant with Kitsu's public app
-- client, as Mihon does). The password is sent once to Kitsu and never stored;
-- only the access/refresh tokens are kept. Ratings use Kitsu's 2-20 scale,
-- shown in the user's rating system (simple / regular / advanced).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local T = {
    id = "kitsu",
    name = "Kitsu",
    site = "https://kitsu.app",
    login_kind = "password",
    supports = { dates = true, remove = true, rereading = true, score = true },
    -- "rereading" = CURRENT with Kitsu's `reconsuming` flag.
    statuses = C.statuses({ "reading", "completed", "on_hold", "dropped", "plan_to_read", "rereading" }),
    login_help = table.concat({
        "Log in with your Kitsu e-mail address and password.",
        "The password is sent only to kitsu.app to obtain a login token and is not saved.",
        "Accounts created with Google/Facebook sign-in need a password set first at",
        "kitsu.app/settings/account.",
    }, "\n"),
}

local GRAPHQL = "https://kitsu.app/api/graphql"
local TOKEN_URL = "https://kitsu.app/api/oauth/token"
-- Kitsu's public first-party client (also used by Mihon/Tachiyomi). Not a user secret.
local CLIENT_ID = "dd031b32d2f56c990b1425efe6c42ad847e7fe3ab46bf1299f05ecd856bdb7dd"
local CLIENT_SECRET = "54d7307928f63414defd96399fc31ba847961ceaecef3a5fd93144e960c0e151"

local TO_API = { reading = "CURRENT", completed = "COMPLETED", on_hold = "ON_HOLD",
    dropped = "DROPPED", plan_to_read = "PLANNED", rereading = "CURRENT" }
local FROM_API = { CURRENT = "reading", COMPLETED = "completed", ON_HOLD = "on_hold",
    DROPPED = "dropped", PLANNED = "plan_to_read" }

-- ---------------------------------------------------------------- scores --
-- Each system lists (display value, ratingTwenty) pairs; 0 = not rated.
local function stars()
    local opts = { { value = 0, label = "-", raw = nil } }
    for i = 1, 10 do
        local v = i / 2
        opts[#opts + 1] = { value = v, label = (v % 1 == 0 and tostring(math.floor(v)) or tostring(v)) .. " ★", raw = i * 2 }
    end
    return opts
end
local function advanced()
    local opts = { { value = 0, label = "-", raw = nil } }
    for raw = 2, 20 do
        local v = raw / 2
        opts[#opts + 1] = { value = v, label = v % 1 == 0 and tostring(math.floor(v)) or tostring(v), raw = raw }
    end
    return opts
end
local SYSTEMS = {
    simple = C.choice({ { value = 0, label = "-" }, { value = 1, label = ":(", raw = 2 },
        { value = 2, label = ":|", raw = 8 }, { value = 3, label = ":)", raw = 14 },
        { value = 4, label = ":D", raw = 20 } }, 1),
    regular = C.choice(stars(), 0.5),
    advanced = C.choice(advanced()), -- 0, then 1..10 by 0.5: not evenly spaced from 0
}
T.SCORE_FORMATS = SYSTEMS

function T.scoreFormat(creds)
    return SYSTEMS[creds and creds.rating_system or ""] or SYSTEMS.advanced
end
-- Depends on the user's Kitsu rating system: function(creds) -> format table.
T.score_format = T.scoreFormat
-- display value → ratingTwenty (nil = clear rating)
function T.toRaw(fmt, v)
    for _, o in ipairs(fmt.options) do if o.value == v then return o.raw end end
    return nil
end
-- ratingTwenty → display value, rounding down to the nearest option (as Kitsu's site does)
function T.fromRaw(fmt, raw)
    raw = C.num(raw)
    if not raw or raw < 2 then return 0 end
    local best = 0
    for _, o in ipairs(fmt.options) do
        if o.raw and o.raw <= raw then best = o.value end
    end
    return best
end

-- ------------------------------------------------------------- transport --
local function gql(http, query, variables, token)
    local headers = {}
    if token then headers.Authorization = "Bearer " .. token end
    local body = { query = query }
    if variables and next(variables) then body.variables = variables end
    local data, code = C.call(http, { name = T.name, url = GRAPHQL, method = "POST",
        json = body, headers = headers, ok_codes = { 200, 400, 401 } })
    if type(data) ~= "table" then C.fail(T.name, "invalid response (HTTP " .. code .. ")") end
    if code == 401 then C.fail(T.name, "HTTP 401 from kitsu.app (log in again)") end
    if type(data.errors) == "table" and next(data.errors) then
        local first = type(data.errors[1]) == "table" and data.errors[1] or {}
        local message = (C.str(first.message) or ""):lower()
        if message:find("authoriz", 1, true) or message:find("not authenticated", 1, true)
            or message:find("token", 1, true) then
            C.fail(T.name, "login rejected (log in again)")
        end
        C.fail(T.name, "request rejected (HTTP " .. code .. "); check the selected manga or retry later")
    end
    if code ~= 200 then C.fail(T.name, "HTTP " .. code .. " from kitsu.app") end
    if type(data.data) ~= "table" then C.fail(T.name, "missing response data") end
    return data.data
end

local function manga_id(remote_id)
    local id = C.int(remote_id)
    if not id or id < 1 or id ~= C.num(remote_id) then C.fail(T.name, "invalid Kitsu manga ID") end
    return id
end

-- ------------------------------------------------------------------ auth --
function T.isLoggedIn(creds)
    return type(creds) == "table" and type(creds.token) == "string" and creds.token ~= ""
end

local function apply_tokens(creds, data)
    if type(data) ~= "table" or not C.str(data.access_token) then C.fail(T.name, "login was not confirmed") end
    creds.token = data.access_token
    creds.refresh_token = C.str(data.refresh_token) or creds.refresh_token
    creds.expires = (C.int(data.created_at) or C.now()) + (C.int(data.expires_in) or 30 * 86400)
end

local function account(http, creds)
    local data = gql(http, "query { currentAccount { id ratingSystem profile { id name } } }", nil, creds.token)
    local acc = C.val(data.currentAccount)
    if type(acc) ~= "table" then C.fail(T.name, "invalid account response") end
    local system = (C.str(acc.ratingSystem) or ""):lower()
    creds.rating_system = SYSTEMS[system] and system or "advanced"
    local profile = C.val(acc.profile)
    creds.user_id = C.str(acc.id)
    creds.username = type(profile) == "table" and C.str(profile.name) or creds.username
    return creds
end

-- input = { username = "e-mail", password = "..." }
function T.login(http, cfg, input)
    if type(input) ~= "table" or not C.str(input.username) or not C.str(input.password) then
        C.fail(T.name, "enter your Kitsu e-mail and password")
    end
    local ok, data = pcall(C.call, http, { name = T.name, url = TOKEN_URL, method = "POST", form = {
        grant_type = "password", username = input.username, password = input.password,
        client_id = CLIENT_ID, client_secret = CLIENT_SECRET } })
    if not ok then
        local code = C.err_code(data)
        if code == 400 or code == 401 then C.fail(T.name, "wrong e-mail or password") end
        error(data, 0)
    end
    local creds = {}
    apply_tokens(creds, data)
    return account(http, creds)
end

-- Phone login (trackers/relay.lua): the user typed the password into the
-- relay's form on the phone; the relay did the password grant with the same
-- public client and passes only the tokens on. Renewal works as usual.
function T.loginWithTokens(http, data)
    local creds = {}
    apply_tokens(creds, data)
    return account(http, creds)
end

function T.refresh(http, creds)
    if not C.str(creds.refresh_token) then C.fail(T.name, "login expired; log in again") end
    local ok, data = pcall(C.call, http, { name = T.name, url = TOKEN_URL, method = "POST", form = {
        grant_type = "refresh_token", refresh_token = creds.refresh_token,
        client_id = CLIENT_ID, client_secret = CLIENT_SECRET } })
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

function T.refreshUser(http, creds)
    return C.with_auth(T, http, creds, function() return account(http, creds) end)
end

local function authed(http, creds, query, variables)
    return C.with_auth(T, http, creds, function() return gql(http, query, variables, creds.token) end)
end

-- ---------------------------------------------------------------- search --
local MANGA_FIELDS = [[
    id slug titles { preferred canonical } chapterCount
    posterImage { views(names: "small") { url } original { url } }
    description(locales: "en") status subtype startDate
]]

local function title_case(s)
    s = C.str(s)
    if not s then return nil end
    if s == "TBA" or s == "OEL" then return s end
    return s:sub(1, 1):upper() .. s:sub(2):lower():gsub("_", " ")
end

local function to_result(m)
    local id = C.int(m.id)
    if not id then return nil end
    local titles = C.val(m.titles)
    local poster = C.val(m.posterImage)
    local cover
    if type(poster) == "table" then
        local views = C.val(poster.views)
        if type(views) == "table" and type(views[1]) == "table" then cover = C.str(views[1].url) end
        local original = C.val(poster.original)
        cover = cover or (type(original) == "table" and C.str(original.url)) or nil
    end
    local desc = C.val(m.description)
    local slug = C.str(m.slug)
    return {
        remote_id = id,
        title = type(titles) == "table" and (C.str(titles.preferred) or C.str(titles.canonical)) or tostring(id),
        cover_url = cover,
        total_chapters = C.total(m.chapterCount),
        publishing_status = title_case(m.status),
        start_year = C.year(m.startDate),
        format = title_case(m.subtype),
        summary = type(desc) == "table" and C.strip_html(desc.en) or C.strip_html(desc),
        url = "https://kitsu.app/manga/" .. (slug or id),
    }
end
T.parseManga = to_result

function T.search(http, creds, query)
    query = C.check_query(T.name, query)
    local token = T.isLoggedIn(creds) and creds.token or nil
    local id = C.id_query(query)
    local list
    if id then
        local q = id:match("^%d+$") and "query ($id: ID!) { findMangaById(id: $id) {" .. MANGA_FIELDS .. "} }"
            or "query ($slug: String!) { findMangaBySlug(slug: $slug) {" .. MANGA_FIELDS .. "} }"
        local data = gql(http, q, id:match("^%d+$") and { id = id } or { slug = id }, token)
        local m = C.val(data.findMangaById) or C.val(data.findMangaBySlug)
        list = type(m) == "table" and { m } or {}
    else
        local data = gql(http, "query ($q: String!) { searchMangaByTitle(title: $q, first: 20) { nodes {"
            .. MANGA_FIELDS .. "} } }", { q = query }, token)
        local conn = C.val(data.searchMangaByTitle)
        list = type(conn) == "table" and C.val(conn.nodes)
        if type(list) ~= "table" then C.fail(T.name, "invalid search response") end
    end
    local results = {}
    for _, m in ipairs(list) do
        if type(m) == "table" and C.str(m.subtype) ~= "NOVEL" then results[#results + 1] = to_result(m) end
    end
    return results
end

function T.url(remote_id) return "https://kitsu.app/manga/" .. C.idstr(remote_id) end

-- ----------------------------------------------------------- list entry --
local ENTRY_FIELDS = "id progress rating status reconsuming startedAt finishedAt"

local function to_state(e, fmt, total)
    local status = FROM_API[C.str(e.status) or ""]
    if not status then C.fail(T.name, "unknown library status") end
    if status == "reading" and e.reconsuming == true then status = "rereading" end
    return {
        library_id = C.str(e.id),
        status = status,
        progress = C.int(e.progress) or 0,
        score = T.fromRaw(fmt, e.rating),
        total_chapters = total,
        start_date = C.iso_day(e.startedAt),
        finish_date = C.iso_day(e.finishedAt),
    }
end

function T.get(http, creds, remote_id)
    local id = manga_id(remote_id)
    local data = authed(http, creds, "query ($id: ID!) { findMangaById(id: $id) { id chapterCount myLibraryEntry { "
        .. ENTRY_FIELDS .. " } } }", { id = tostring(id) })
    local m = C.val(data.findMangaById)
    if type(m) ~= "table" then C.fail(T.name, "manga not found") end
    local total = C.total(m.chapterCount)
    local e = C.val(m.myLibraryEntry)
    if type(e) ~= "table" then return nil, { total_chapters = total } end
    return to_state(e, T.scoreFormat(creds), total)
end

local function payload_entry(data, op)
    local le = C.val(data.libraryEntry)
    local res = type(le) == "table" and C.val(le[op])
    if type(res) ~= "table" then C.fail(T.name, op .. " was not confirmed") end
    local errors = C.val(res.errors)
    if type(errors) == "table" and next(errors) then C.fail(T.name, op .. " rejected by Kitsu") end
    local entry = C.val(res.libraryEntry)
    if type(entry) ~= "table" then C.fail(T.name, op .. " was not confirmed") end
    return entry
end

local function iso(date)
    if date == false then return C.NULL end
    return date .. "T00:00:00Z"
end

function T.update(http, creds, remote_id, changes, current)
    local id = manga_id(remote_id)
    changes = changes or {}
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
    local total = current and current.total_chapters or nil
    -- current: nil = unknown (read first), false = known absent, table = state.
    if current == false then current = nil
    elseif current == nil then
        local info
        current, info = T.get(http, creds, id)
        total = (current and current.total_chapters) or (info and info.total_chapters)
    end
    local vars, decl, fields = {}, {}, {}
    local function add(name, typ, value)
        vars[name] = value
        decl[#decl + 1] = "$" .. name .. ": " .. typ
        fields[#fields + 1] = name .. ": $" .. name
    end
    local op
    if current and current.library_id then
        op = "update"
        add("id", "ID!", tostring(current.library_id))
    else
        op = "create"
        status = status or ((progress or 0) > 0 and "reading" or "plan_to_read")
        add("mediaId", "ID!", tostring(id))
        fields[#fields + 1] = "mediaType: MANGA"
    end
    if status ~= nil then
        add("status", "LibraryEntryStatusEnum!", TO_API[status])
        add("reconsuming", "Boolean", status == "rereading")
    end
    if progress ~= nil then add("progress", "Int", progress) end
    if score ~= nil then
        local raw = T.toRaw(fmt, score)
        add("rating", "Int", raw == nil and C.NULL or raw)
    end
    if changes.start_date ~= nil then add("startedAt", "ISO8601DateTime", iso(changes.start_date)) end
    if changes.finish_date ~= nil then add("finishedAt", "ISO8601DateTime", iso(changes.finish_date)) end
    local query = "mutation (" .. table.concat(decl, ", ") .. ") { libraryEntry { " .. op
        .. "(input: { " .. table.concat(fields, ", ") .. " }) { errors { message } libraryEntry { "
        .. ENTRY_FIELDS .. " } } } }"
    local entry = payload_entry(authed(http, creds, query, vars), op)
    local state = to_state(entry, fmt, total)
    if progress ~= nil and state.progress ~= progress then
        C.fail(T.name, "did not confirm the requested progress; refresh before retrying")
    end
    return state
end

function T.remove(http, creds, remote_id)
    local current = T.get(http, creds, remote_id)
    if not current then return true end
    payload_entry(authed(http, creds, "mutation ($id: ID!) { libraryEntry { delete(input: { id: $id }) { errors { message } libraryEntry { id } } } }",
        { id = tostring(current.library_id) }), "delete")
    return true
end

return T
