-- MangaUpdates (Baka-Updates) tracker, API v1. Username/password login returns
-- a session token (the password is not stored). Lists map to statuses as in
-- Mihon: 0 reading, 1 wish, 2 complete, 3 unfinished, 4 on hold. Ratings are
-- 1.0-10.0 via the separate /series/{id}/rating endpoint. No reading dates.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local T = {
    id = "mangaupdates",
    name = "MangaUpdates",
    site = "https://www.mangaupdates.com",
    login_kind = "password",
    supports = { dates = false, remove = true, rereading = false, score = true },
    statuses = C.statuses({ "reading", "completed", "on_hold", "dropped", "plan_to_read" }, {
        reading = "Reading list", completed = "Complete list", on_hold = "On hold list",
        dropped = "Unfinished list", plan_to_read = "Wish list",
    }),
    score_format = C.points(10, 0.1),
    login_help = table.concat({
        "Log in with your MangaUpdates (mangaupdates.com) username and password.",
        "The password is sent only to api.mangaupdates.com to obtain a session token",
        "and is not saved. Only the five standard lists are supported.",
    }, "\n"),
}

local API = "https://api.mangaupdates.com/v1"
local TO_LIST = { reading = 0, plan_to_read = 1, completed = 2, dropped = 3, on_hold = 4 }
local FROM_LIST = {}
for k, v in pairs(TO_LIST) do FROM_LIST[v] = k end

function T.scoreFormat() return T.score_format end

local function series_id(remote_id)
    local id = C.int(remote_id)
    if not id or id < 1 or id ~= C.num(remote_id) or id >= 2 ^ 53 then
        C.fail(T.name, "invalid MangaUpdates series ID")
    end
    return id
end

function T.isLoggedIn(creds)
    return type(creds) == "table" and type(creds.token) == "string" and creds.token ~= ""
end

local function api(http, creds, opts)
    opts.name = T.name
    if not T.isLoggedIn(creds) then C.fail(T.name, "not logged in") end
    opts.headers = { Authorization = "Bearer " .. creds.token }
    return C.call(http, opts)
end

-- ------------------------------------------------------------------ auth --
-- input = { username =, password = }
function T.login(http, cfg, input)
    if type(input) ~= "table" or not C.str(input.username) or not C.str(input.password) then
        C.fail(T.name, "enter your MangaUpdates username and password")
    end
    local data, code = C.call(http, { name = T.name, url = API .. "/account/login", method = "PUT",
        json = { username = input.username, password = input.password }, ok_codes = { 200, 400, 401 } })
    local ctx = type(data) == "table" and C.val(data.context)
    if code ~= 200 or type(ctx) ~= "table" or not C.str(ctx.session_token) then
        C.fail(T.name, "wrong username or password")
    end
    local creds = { token = ctx.session_token, user_id = C.int(ctx.uid) }
    local ok, profile = pcall(api, http, creds, { url = API .. "/account/profile" })
    creds.username = ok and type(profile) == "table" and C.str(profile.username) or C.str(input.username)
    return creds
end

-- Phone login (trackers/relay.lua): the relay logged in with the username and
-- password typed on the phone and passes only the session token on.
function T.loginWithTokens(http, data)
    if type(data) ~= "table" or not C.str(data.access_token) then C.fail(T.name, "login was not confirmed") end
    local creds = { token = data.access_token, user_id = C.int(data.user_id) }
    local ok, profile = pcall(api, http, creds, { url = API .. "/account/profile" })
    creds.username = ok and type(profile) == "table" and C.str(profile.username) or nil
    return creds
end

-- Ends the session server-side (best effort); the caller then drops creds.
function T.logout(http, creds)
    if T.isLoggedIn(creds) then
        pcall(api, http, creds, { url = API .. "/account/logout", method = "DELETE", raw = true })
    end
    return true
end

-- ---------------------------------------------------------------- search --
local function to_result(r)
    local id = C.int(r.series_id)
    if not id then return nil end
    local img = C.val(r.image)
    local url = type(img) == "table" and C.val(img.url)
    local status = C.str(r.status)
    if not status and r.completed ~= nil then status = r.completed == true and "Complete" or "Ongoing" end
    return {
        remote_id = id,
        title = C.strip_html(r.title) or tostring(id),
        cover_url = type(url) == "table" and (C.str(url.original) or C.str(url.thumb)) or nil,
        total_chapters = nil, -- MangaUpdates does not publish a total chapter count
        latest_chapter = C.total(r.latest_chapter),
        publishing_status = status,
        start_year = C.year(r.year),
        format = C.str(r.type),
        summary = C.strip_html(r.description),
        url = C.str(r.url) or T.url(id),
    }
end
T.parseRecord = to_result

function T.search(http, creds, query)
    query = C.check_query(T.name, query)
    local headers = T.isLoggedIn(creds) and { Authorization = "Bearer " .. creds.token } or nil
    local id = C.id_query(query)
    if id then
        -- Accept numeric IDs and the base-36 slugs used in mangaupdates.com URLs.
        local num = id:match("^%d+$") and tonumber(id) or tonumber(id, 36)
        if not num then return {} end
        local data, code = C.call(http, { name = T.name, url = API .. "/series/" .. C.idstr(series_id(num)),
            headers = headers, ok_codes = { 200, 404 } })
        if code == 404 or type(data) ~= "table" then return {} end
        return { to_result(data) }
    end
    local data = C.call(http, { name = T.name, url = API .. "/series/search", method = "POST",
        headers = headers, json = { search = query, perpage = 25, filter_types = { "drama cd", "novel" } } })
    local list = type(data) == "table" and C.val(data.results)
    if type(list) ~= "table" then C.fail(T.name, "invalid search response") end
    local results = {}
    for _, item in ipairs(list) do
        local record = type(item) == "table" and C.val(item.record)
        if type(record) == "table" then results[#results + 1] = to_result(record) end
    end
    return results
end

function T.url(remote_id)
    local id = C.int(remote_id)
    if not id then return "https://www.mangaupdates.com/" end
    -- Series pages use base-36 IDs: https://www.mangaupdates.com/series/<b36>
    local digits, out = "0123456789abcdefghijklmnopqrstuvwxyz", ""
    while id > 0 do
        local r = id % 36
        out = digits:sub(r + 1, r + 1) .. out
        id = (id - r) / 36
    end
    return "https://www.mangaupdates.com/series/" .. out
end

-- ----------------------------------------------------------- list entry --
local function rating(http, creds, id)
    local ok, data, code = pcall(api, http, creds, { url = API .. "/series/" .. C.idstr(id) .. "/rating",
        ok_codes = { 200, 404 } })
    if not ok or code ~= 200 or type(data) ~= "table" then return 0 end
    return C.num(data.rating) or 0
end

function T.get(http, creds, remote_id)
    local id = series_id(remote_id)
    local data, code = api(http, creds, { url = API .. "/lists/series/" .. C.idstr(id), ok_codes = { 200, 404 } })
    if code == 404 then return nil, {} end
    if type(data) ~= "table" then C.fail(T.name, "invalid list response") end
    local list_id = C.int(data.list_id)
    local st = C.val(data.status)
    local status = FROM_LIST[list_id or 0]
    if not status then
        -- Custom user lists: report as reading so progress still syncs.
        status = "reading"
    end
    return {
        status = status,
        list_id = list_id,
        progress = type(st) == "table" and C.int(st.chapter) or 0,
        score = rating(http, creds, id),
    }
end

local function check_ok(data)
    -- Responses look like { status = "success"|"exception", reason = ... }.
    if type(data) == "table" and C.str(data.status) and data.status ~= "success" then
        C.fail(T.name, "update rejected by MangaUpdates")
    end
end

function T.update(http, creds, remote_id, changes, current)
    local id = series_id(remote_id)
    changes = changes or {}
    local score = C.check_score(T.name, T.score_format, changes.score)
    if score ~= nil and score ~= 0 and score < 1 then C.fail(T.name, "score must be 0 or 1.0-10.0") end
    local status = changes.status
    if status ~= nil and TO_LIST[status] == nil then C.fail(T.name, "unsupported status " .. tostring(status)) end
    local progress = changes.progress
    if progress ~= nil and (C.int(progress) ~= progress or progress < 0) then
        C.fail(T.name, "progress must be a whole number")
    end
    -- current: nil = unknown (read first), false = known absent, table = state.
    if current == false then current = nil elseif current == nil then current = T.get(http, creds, id) end
    local state = {}
    for k, v in pairs(current or {}) do state[k] = v end
    local item = { series = { id = id } }
    if current == nil then
        status = status or ((progress or 0) > 0 and "reading" or "plan_to_read")
        item.list_id = TO_LIST[status]
        if progress ~= nil then item.status = { chapter = progress } end
        check_ok(api(http, creds, { url = API .. "/lists/series", method = "POST", json = { item } }))
        state.progress, state.score = progress or 0, 0
    elseif status ~= nil or progress ~= nil then
        -- Keep a custom list unless a status was explicitly chosen.
        item.list_id = status and TO_LIST[status] or current.list_id or TO_LIST[current.status]
        item.status = { chapter = progress or current.progress or 0 }
        check_ok(api(http, creds, { url = API .. "/lists/series/update", method = "POST", json = { item } }))
    end
    state.status = status or state.status
    state.list_id = status and TO_LIST[status] or state.list_id
    if progress ~= nil then state.progress = progress end
    if score ~= nil then
        if score == 0 then
            api(http, creds, { url = API .. "/series/" .. C.idstr(id) .. "/rating", method = "DELETE",
                ok_codes = { 200, 204, 404 }, raw = true })
        else
            check_ok(api(http, creds, { url = API .. "/series/" .. C.idstr(id) .. "/rating", method = "PUT",
                json = { rating = score } }))
        end
        state.score = score
    end
    return state
end

function T.remove(http, creds, remote_id)
    local id = series_id(remote_id)
    check_ok(api(http, creds, { url = API .. "/lists/series/delete", method = "POST", json = { id },
        ok_codes = { 200, 404 } }))
    return true
end

return T
