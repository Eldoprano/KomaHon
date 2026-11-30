-- Tracker registry and the shared auto-update rule. See TRACKING.md.
--
--   local Trackers = dofile(HERE .. "trackers/init.lua")
--   for _, T in ipairs(Trackers.list()) do ... T.id, T.name, T.statuses ... end
--   local results = Trackers.onChapterRead(http, settings.trackers, entry, 12)
--
-- Every call may refresh OAuth tokens in place inside settings.trackers[id];
-- callers persist `settings.trackers` (and the library entry) afterwards.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local C = dofile(HERE .. "common.lua")

local Trackers = { common = C }
Trackers.ORDER = { "anilist", "mal", "kitsu", "mangaupdates", "shikimori", "bangumi" }
local FILES = { anilist = "anilist.lua", mal = "myanimelist.lua", kitsu = "kitsu.lua",
    mangaupdates = "mangaupdates.lua", shikimori = "shikimori.lua", bangumi = "bangumi.lua" }

local loaded = {}
function Trackers.get(id)
    if loaded[id] == nil then
        local file = FILES[id]
        if not file then return nil end
        loaded[id] = dofile(HERE .. file)
    end
    return loaded[id]
end

function Trackers.list()
    local list = {}
    for _, id in ipairs(Trackers.ORDER) do list[#list + 1] = Trackers.get(id) end
    return list
end

-- Inject a module (tests or a future tracker) without touching ORDER files.
function Trackers.register(T, position)
    assert(type(T) == "table" and type(T.id) == "string", "tracker needs an id")
    loaded[T.id] = T
    FILES[T.id] = FILES[T.id] or false
    local present = false
    for _, id in ipairs(Trackers.ORDER) do if id == T.id then present = true end end
    if not present then table.insert(Trackers.ORDER, position or #Trackers.ORDER + 1, T.id) end
end

function Trackers.isLoggedIn(id, creds)
    local T = Trackers.get(id)
    return T ~= nil and T.isLoggedIn(creds) == true
end

function Trackers.scoreFormat(id, creds)
    local T = Trackers.get(id)
    if not T then return nil end
    return T.scoreFormat and T.scoreFormat(creds) or T.score_format
end
Trackers.scoreOptions = C.score_options
Trackers.scoreLabel = C.score_label

function Trackers.statusLabel(id, key)
    local T = Trackers.get(id)
    for _, s in ipairs(T and T.statuses or {}) do if s.key == key then return s.label end end
    return C.STATUS_LABELS[key] or tostring(key or "-")
end

-- Settings left after logging out: client IDs the user entered are kept so the
-- next login does not require retyping them. Tokens are dropped.
function Trackers.logout(http, id, creds)
    local T = Trackers.get(id)
    if T and T.logout and http then pcall(T.logout, http, creds) end
    return C.keep(creds, { "client_id", "client_secret", "redirect_uri", "app_name" })
end

-- Copy the fields of a remote state into the entry's link table.
function Trackers.applyState(link, state)
    if type(link) ~= "table" or type(state) ~= "table" then return link end
    for _, k in ipairs({ "status", "progress", "score", "start_date", "finish_date", "library_id" }) do
        if state[k] ~= nil then link[k] = state[k] end
    end
    -- A cleared date comes back as nil: mirror it.
    if state.start_date == nil and link.start_date and state.status then link.start_date = nil end
    if state.finish_date == nil and link.finish_date and state.status then link.finish_date = nil end
    if state.total_chapters then link.total_chapters = state.total_chapters end
    link.synced = C.now()
    return link
end

--- Other titles of a library manga to search a tracker for: its alternative
-- titles, the titles its other trackers know it by, and the one its address
-- names. `except` is the tracker being searched.
function Trackers.otherTitles(entry, except)
    local list = {}
    if type(entry) ~= "table" then return list end
    local manga = type(entry.manga) == "table" and entry.manga or {}
    for _, title in ipairs(type(manga.alt_titles) == "table" and manga.alt_titles or {}) do
        if type(title) == "string" then list[#list + 1] = title end
    end
    local ids = {}
    for id, link in pairs(type(entry.trackers) == "table" and entry.trackers or {}) do
        if id ~= except and type(link) == "table" and type(link.title) == "string" then ids[#ids + 1] = id end
    end
    table.sort(ids)
    for _, id in ipairs(ids) do list[#list + 1] = entry.trackers[id].title end
    list[#list + 1] = C.slug_title(manga.url) or C.slug_title(tostring(manga.id or ""))
    return list
end

--- Searches tracker `id` for `query`; when that finds nothing, for simpler
-- forms of it and for `others` (see C.search_forms). Returns the results of
-- the first form that found any, and that form.
function Trackers.search(http, id, creds, query, others)
    local T = Trackers.get(id)
    if not T then C.fail("Tracker", "unknown tracker " .. tostring(id)) end
    query = C.check_query(T.name, query)
    return C.search_any(function(form) return T.search(http, creds, form) end, C.search_forms(query, others))
end

-- Build the link stored in entry.trackers[id] from a search result.
function Trackers.linkFromResult(id, result)
    return { remote_id = result.remote_id, title = result.title, url = result.url,
        total_chapters = result.total_chapters, cover_url = result.cover_url }
end

-- Bind a search result to a library entry like Mihon's bind(): reuse the
-- user's existing list entry, or add it (reading when chapters were read,
-- otherwise plan to read). Never lowers remote progress.
function Trackers.bind(http, settings_trackers, entry, id, result, local_progress)
    local T = Trackers.get(id)
    if not T then C.fail("Trackers", "unknown tracker " .. tostring(id)) end
    local creds = settings_trackers and settings_trackers[id]
    if not T.isLoggedIn(creds) then C.fail(T.name, "not logged in") end
    entry.trackers = entry.trackers or {}
    local link = Trackers.linkFromResult(id, result)
    local current, info = T.get(http, creds, result.remote_id)
    link.total_chapters = link.total_chapters or (current and current.total_chapters)
        or (info and info.total_chapters)
    local read = C.int(local_progress) or 0
    local state
    if current then
        local changes = {}
        if read > (current.progress or 0) then
            changes.progress = read
            if current.status == "plan_to_read" or current.status == "on_hold" or current.status == "dropped" then
                changes.status = "reading"
            end
        end
        state = next(changes) and T.update(http, creds, result.remote_id, changes, current) or current
    else
        local changes = { status = read > 0 and "reading" or "plan_to_read" }
        if read > 0 then
            changes.progress = read
            if T.supports.dates then changes.start_date = C.today() end
        end
        state = T.update(http, creds, result.remote_id, changes, false)
    end
    Trackers.applyState(link, state)
    entry.trackers[id] = link
    return link
end

-- Mihon's auto-update when a chapter is finished:
--   * only ever increase progress (never decrease, never re-send equal);
--   * plan_to_read / on_hold / dropped (or not on the list) -> reading;
--     rereading stays rereading; completed stays completed;
--   * reaching total_chapters -> completed (+ finish date);
--   * first progress on an entry without a start date -> start date today.
-- `chapter_number` may be fractional (10.5 counts as 10 chapters read).
-- Returns { [id] = { updated = bool, skipped = reason?, error = msg?, state = {...} } }
-- and never raises. `entry.trackers[id]` is updated in place on success.
-- opts.trackers = { "anilist", ... } limits which links are processed.
function Trackers.onChapterRead(http, settings_trackers, entry, chapter_number, opts)
    local results = {}
    local ok, err = pcall(function()
        opts = opts or {}
        if type(entry) ~= "table" or type(entry.trackers) ~= "table" then return end
        local chapter = C.num(chapter_number)
        if not chapter or chapter < 1 then
            for id in pairs(entry.trackers) do results[id] = { updated = false, skipped = "no chapter number" } end
            return
        end
        chapter = math.floor(chapter + 1e-9)
        local only
        if opts.trackers then
            only = {}
            for _, id in ipairs(opts.trackers) do only[id] = true end
        end
        for id, link in pairs(entry.trackers) do
            if not only or only[id] then
                results[id] = Trackers.updateOne(http, settings_trackers, id, link, chapter)
            end
        end
    end)
    if not ok then results._error = C.message(err) end
    return results
end

function Trackers.updateOne(http, settings_trackers, id, link, chapter)
    local T = Trackers.get(id)
    if not T then return { updated = false, skipped = "unknown tracker" } end
    if type(link) ~= "table" or link.remote_id == nil then return { updated = false, skipped = "not linked" } end
    local creds = type(settings_trackers) == "table" and settings_trackers[id] or nil
    if not T.isLoggedIn(creds) then return { updated = false, skipped = "not logged in" } end
    -- Cheap local check first (as Mihon): nothing to do when already beyond.
    if C.num(link.progress) and chapter <= link.progress then
        return { updated = false, skipped = "already at or beyond this chapter" }
    end
    local ok, res = pcall(function()
        local current, info = T.get(http, creds, link.remote_id)
        local total = (current and current.total_chapters) or (info and info.total_chapters)
            or C.total(link.total_chapters)
        if current and chapter <= (current.progress or 0) then
            Trackers.applyState(link, current)
            return { updated = false, skipped = "remote already at or beyond this chapter", state = current }
        end
        local changes = { progress = chapter }
        local status = current and current.status
        if status ~= "completed" then
            if total and chapter >= total and C.has_status(T, "completed") then
                changes.status = "completed"
                if T.supports.dates and not (current and current.finish_date) then changes.finish_date = C.today() end
            elseif status ~= "rereading" and status ~= "reading" then
                changes.status = "reading"
            end
        end
        if T.supports.dates and not (current and current.start_date)
            and (not current or (current.progress or 0) == 0) then
            changes.start_date = C.today()
        end
        local state = T.update(http, creds, link.remote_id, changes, current or false)
        if total and not state.total_chapters then state.total_chapters = total end
        Trackers.applyState(link, state)
        return { updated = true, state = state }
    end)
    if ok then return res end
    return { updated = false, error = C.message(res) }
end

-- ------------------------------------------------------ USB paste files --
-- Long tokens/codes cannot be typed on e-ink. The UI can write the login URL
-- to <settings>/mangalibrary-<id>-login.txt (open it on a computer over USB)
-- and read the pasted token, code or redirect address back from
-- <settings>/mangalibrary-<id>-token.txt (the AniList name ANILIST.md uses).
function Trackers.loginFilePath(dir, id) return dir .. "/mangalibrary-" .. id .. "-login.txt" end
function Trackers.codeFilePath(dir, id) return dir .. "/mangalibrary-" .. id .. "-token.txt" end

function Trackers.writeLoginFile(dir, id, url)
    local path = Trackers.loginFilePath(dir, id)
    local f = assert(io.open(path, "wb"), "Cannot write " .. path)
    f:write(url, "\n\nOpen this address in a browser, approve access, then save the token,\n",
        "code or final browser address into mangalibrary-", id, "-token.txt next to this file.\n")
    f:close()
    return path
end

-- Returns the trimmed first non-empty line (max 16 KiB) and removes the file.
function Trackers.readCodeFile(dir, id, keep)
    local path = Trackers.codeFilePath(dir, id)
    local f = io.open(path, "rb")
    if not f then C.fail("Import", "file mangalibrary-" .. id .. "-token.txt not found in the settings folder") end
    local data = f:read(16385) or ""
    f:close()
    if #data > 16384 then C.fail("Import", "file is too large") end
    data = data:gsub("^\239\187\191", "") -- UTF-8 BOM from Windows editors
    local value
    for line in data:gmatch("[^\r\n]+") do
        line = C.trim(line)
        if line ~= "" then value = line; break end
    end
    if not value then C.fail("Import", "file is empty") end
    if not keep then os.remove(path) end
    return value
end

-- ------------------------------------------------------------ migration --
-- Map the legacy single-AniList settings (anilist_token, entry.anilist) onto
-- the shared model. Returns true when something changed.
function Trackers.migrateLegacy(settings_trackers, legacy_token, library)
    local changed = false
    if type(settings_trackers) == "table" and type(legacy_token) == "string" and legacy_token ~= ""
        and not Trackers.isLoggedIn("anilist", settings_trackers.anilist) then
        local creds = settings_trackers.anilist or {}
        creds.token = legacy_token
        creds.expires = C.jwt_exp(legacy_token)
        settings_trackers.anilist = creds
        changed = true
    end
    for _, entry in pairs(library or {}) do
        if type(entry) == "table" and type(entry.anilist) == "table" and entry.anilist.id then
            entry.trackers = entry.trackers or {}
            if not entry.trackers.anilist then
                entry.trackers.anilist = { remote_id = entry.anilist.id, title = entry.anilist.title,
                    url = "https://anilist.co/manga/" .. C.idstr(entry.anilist.id) }
                changed = true
            end
        end
    end
    return changed
end

return Trackers
