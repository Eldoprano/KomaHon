-- Live tracker check against public endpoints. NOT part of run.py.
-- No accounts, no credentials: searches are public, and "probes" send the
-- tracker's real GraphQL read/write documents WITHOUT any Authorization header
-- so the server validates the document and then refuses it as unauthenticated.
-- A schema validation error (unknown field/argument/type) fails the check.
--
--   cd <runtime> && MANGA_REPO=<repo> SDL_VIDEODRIVER=dummy timeout 180 \
--     ./luajit -lsetupkoenv <repo>/tools/manga-tests/trackers_live.lua <repo>
require("setupkoenv")
local repo = os.getenv("MANGA_REPO") or arg[1] or "."
local plugin = repo .. "/plugins/mangalibrary.koplugin/"
local Client = dofile(plugin .. "http.lua")
local Trackers = dofile(plugin .. "trackers/init.lua")
local json = require("dkjson")
local socket = require("socket")

local MAX_REQUESTS, MAX_SECONDS, GAP = 18, 150, 1.5
local report_path = os.getenv("TRACKERS_LIVE_REPORT") or "/tmp/kobo-manga-trackers-live.json"
local started = socket.gettime()
local report = { started_utc = os.date("!%Y-%m-%dT%H:%M:%SZ"), requests = 0, checks = {} }
local function checkpoint(stage)
    report.stage, report.elapsed = stage, math.floor(socket.gettime() - started)
    local f = assert(io.open(report_path .. ".part", "wb"))
    f:write(json.encode(report, { indent = true })); f:close()
    os.rename(report_path .. ".part", report_path)
    print(string.format("[trackers live] %s; requests=%d; elapsed=%ds", stage, report.requests, report.elapsed))
    io.stdout:flush()
end

local real = Client.new()
local last = 0
-- Proxy: request cap, time cap, polite gap, never forwards credentials, keeps
-- the last raw body for schema-error inspection.
local http = { last_body = nil }
function http:request(req)
    assert(report.requests < MAX_REQUESTS, "live request cap reached")
    assert(socket.gettime() - started < MAX_SECONDS, "live time cap reached")
    local wait = GAP - (socket.gettime() - last)
    if wait > 0 then socket.sleep(wait) end
    report.requests = report.requests + 1
    local headers = {}
    for k, v in pairs(req.headers or {}) do
        local n = k:lower()
        if n ~= "authorization" and n ~= "cookie" then headers[k] = v end
    end
    local r = {}
    for k, v in pairs(req) do r[k] = v end
    r.headers = headers
    r.full = true
    -- Accept auth failures so the body can be inspected.
    r.ok_codes = { 200, 201, 202, 204, 400, 401, 403, 404, 422, 500 }
    local res = real:request(r)
    last = socket.gettime()
    self.last_body, self.last_code = res.body, res.code
    -- Re-apply the caller's ok_codes like the real transport would.
    local accepted = false
    for _, c in ipairs(req.ok_codes or { 200 }) do if c == res.code then accepted = true end end
    if not accepted then error("HTTP " .. res.code .. " from " .. (req.url:match("^https://([^/]+)") or "?"), 0) end
    if req.full then return res end
    return res.body
end

local failures = 0
local function record(name, ok, detail)
    report.checks[#report.checks + 1] = { name = name, ok = ok, detail = detail }
    if not ok then failures = failures + 1 end
    print((ok and "PASS " or "FAIL ") .. name .. (detail and (": " .. detail) or ""))
    io.stdout:flush()
end

local VALIDATION = { "Cannot query field", "Unknown argument", "Unknown type", "is not defined",
    "Syntax Error", "Expected type", "Variable \"", "doesn't exist on type", "Field '", "Argument '",
    "parse error", "Parse error", "expected type", "isn't a defined input field", "doesn't accept argument" }
local function schema_errors(body)
    local data = type(body) == "string" and json.decode(body)
    local out = {}
    if type(data) == "table" and type(data.error) == "table" then data.errors = { data.error } end -- Kitsu 500s
    if type(data) == "table" and type(data.errors) == "table" then
        for _, e in ipairs(data.errors) do
            local m = type(e) == "table" and tostring(e.message) or tostring(e)
            for _, p in ipairs(VALIDATION) do
                if m:find(p, 1, true) then out[#out + 1] = m:sub(1, 160); break end
            end
        end
    end
    return out
end
local function first_error(body)
    local data = type(body) == "string" and json.decode(body)
    local e = type(data) == "table" and (type(data.errors) == "table" and data.errors[1] or data.error)
    return e and tostring(type(e) == "table" and e.message or e):sub(1, 100) or "(none)"
end

local function search_check(id, query, expect)
    local T = Trackers.get(id)
    local ok, res = pcall(T.search, http, nil, query)
    if not ok then return record(id .. " search", false, tostring(res)) end
    local hit
    for _, r in ipairs(res) do
        if tostring(r.title):lower():find(expect:lower(), 1, true) then hit = r; break end
    end
    local good = hit and type(hit.remote_id) == "number" and hit.url and hit.url:find("^https://")
        and (hit.cover_url == nil or hit.cover_url:find("^https://"))
    record(id .. " search", good ~= nil and good ~= false, string.format("%d results; hit=%s id=%s chapters=%s status=%s year=%s format=%s cover=%s",
        #res, hit and hit.title or "-", hit and tostring(hit.remote_id) or "-", hit and tostring(hit.total_chapters) or "-",
        hit and tostring(hit.publishing_status) or "-", hit and tostring(hit.start_year) or "-",
        hit and tostring(hit.format) or "-", hit and (hit.cover_url and "yes" or "no") or "-"))
    report[id .. "_hit"] = hit and { remote_id = hit.remote_id, title = hit.title } or nil
    checkpoint(id .. " search done")
    return hit
end

-- Run a tracker call with a placeholder token (stripped by the proxy) and
-- report whether the server accepted the document's shape.
local function probe(label, fn)
    http.last_body = nil
    local ok, res = pcall(fn)
    local bad = schema_errors(http.last_body)
    record(label, #bad == 0, (#bad > 0 and table.concat(bad, " | "))
        or string.format("HTTP %s, call %s (%s); server said: %s", tostring(http.last_code),
            ok and "returned" or "refused", ok and type(res) or tostring(res), first_error(http.last_body)))
end

checkpoint("starting")
local ok, err = pcall(function()
    local fake = { token = "probe-placeholder-not-sent", score_format = "POINT_10", rating_system = "advanced",
        expires = os.time() + 86400 }

    -- AniList: search, list-entry read, SaveMediaListEntry + DeleteMediaListEntry documents
    local al = search_check("anilist", "Yotsuba to", "Yotsuba")
    if al then
        local A = Trackers.get("anilist")
        probe("anilist get document", function() return A.get(http, fake, al.remote_id) end)
        probe("anilist update document", function()
            return A.update(http, fake, al.remote_id, { progress = 1, status = "reading", score = 7,
                start_date = "2026-01-02", finish_date = false }, { library_id = 1 })
        end)
        probe("anilist add document", function()
            return A.update(http, fake, al.remote_id, { progress = 1 }, false)
        end)
    end

    -- Kitsu: search, myLibraryEntry read, create/update mutations
    local ki = search_check("kitsu", "Yotsubato", "Yotsuba")
    if ki then
        local K = Trackers.get("kitsu")
        probe("kitsu get document", function() return K.get(http, fake, ki.remote_id) end)
        probe("kitsu update document", function()
            return K.update(http, fake, ki.remote_id, { progress = 1, status = "rereading", score = 7.5,
                start_date = "2026-01-02", finish_date = false }, { library_id = "1" })
        end)
        probe("kitsu create document", function()
            return K.update(http, fake, ki.remote_id, { progress = 1, start_date = "2026-01-02" }, false)
        end)
    end

    -- MangaUpdates: search and id: (base-36) lookup
    local mu = search_check("mangaupdates", "Yotsuba to!", "Yotsuba")
    if mu then
        local MU = Trackers.get("mangaupdates")
        local slug = MU.url(mu.remote_id):match("/series/(%w+)$")
        local okid, res = pcall(MU.search, http, nil, "id:" .. slug)
        record("mangaupdates id lookup", okid and res[1] and res[1].remote_id == mu.remote_id,
            okid and (slug .. " -> " .. tostring(res[1] and res[1].title)) or tostring(res))
        checkpoint("mangaupdates id done")
    end

    -- Shikimori: search + userRate document; Bangumi: search
    local sh = search_check("shikimori", "Cello Mellow", "Cello")
    if sh then
        local S = Trackers.get("shikimori")
        probe("shikimori get document", function() return S.get(http, fake, sh.remote_id) end)
    end
    search_check("bangumi", "四叶妹妹", "四叶")
end)
if not ok then record("live run", false, tostring(err)) end
report.failures = failures
checkpoint(failures == 0 and "finished OK" or ("finished with " .. failures .. " failures"))
os.exit(failures == 0 and 0 or 1)
