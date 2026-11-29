-- Shared, network-free helpers for source adapters: page numbers, chapter
-- numbers, publication status, upload dates (absolute and relative).
local C = {}

function C.page(page)
    return math.max(1, math.floor(tonumber(page) or 1))
end

-- Days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's algorithm).
local function days_from_civil(y, m, d)
    y = m <= 2 and y - 1 or y
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

-- Unix seconds for a UTC calendar time (os.time would use local time).
function C.utc(y, m, d, hh, mm, ss)
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if not (y and m and d) or m < 1 or m > 12 or d < 1 or d > 31 then return nil end
    return days_from_civil(y, m, d) * 86400 + (tonumber(hh) or 0) * 3600
        + (tonumber(mm) or 0) * 60 + (tonumber(ss) or 0)
end

local MONTHS = {
    jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8,
    sep = 9, sept = 9, oct = 10, nov = 11, dec = 12,
    -- Spanish / Portuguese / French / German / Italian short forms that differ
    ene = 1, fev = 2, abr = 4, mai = 5, ago = 8, set = 9, out = 10, dez = 12, dic = 12,
    janv = 1, fevr = 2, avr = 4, juin = 6, juil = 7, aout = 8, gen = 1, giu = 6, lug = 7,
    okt = 10, maerz = 3, mrz = 3,
}
C.MONTHS = MONTHS

local UNITS = {
    second = 1, sec = 1, s = 1, minute = 60, min = 60, mins = 60, m = 60, hour = 3600, hr = 3600, h = 3600,
    day = 86400, d = 86400, week = 604800, w = 604800, month = 2592000, mo = 2592000,
    year = 31536000, yr = 31536000, y = 31536000,
}

local function month_of(word)
    word = word:lower():gsub("%.", "")
    return MONTHS[word] or MONTHS[word:sub(1, 4)] or MONTHS[word:sub(1, 3)]
end

-- Parse an upload date into unix seconds (UTC). Understands ISO 8601,
-- "Jan 02, 2024", "02 Jan 2024", "January 2, 2024 10:20", "2024/01/02",
-- relative "3 hours ago", "yesterday", "today", "just now". `order` is "mdy"
-- (default) or "dmy" for numeric dates such as 01/02/2024. `now` for tests.
function C.date(s, order, now)
    if not s then return nil end
    s = tostring(s):gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil end
    now = now or os.time()
    local lower = s:lower()
    if lower:find("just now", 1, true) or lower == "now" or lower:find("^today") then return now end
    if lower:find("^yesterday") then return now - 86400 end
    local n, unit = lower:match("(%d+)%s*([a-z]+)%.?%s+ago")
    if not n then
        local article
        article, unit = lower:match("^(an?)%s+([a-z]+)%s+ago")
        if article then n = 1 end
    end
    if n and unit then
        unit = unit:gsub("s$", "")
        local secs = UNITS[unit]
        if secs then return now - tonumber(n) * secs end
    end
    -- ISO 8601: 2024-01-02, 2024-01-02T03:04:05(.123)(Z|+01:00)
    local y, m, d, rest = s:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)(.*)$")
    if y then
        local hh, mi, ss = rest:match("^[T%s](%d%d):(%d%d):?(%d?%d?)")
        local t = C.utc(y, m, d, hh, mi, ss ~= "" and ss or 0)
        if t then
            local sign, oh, om = rest:match("([%+%-])(%d%d):?(%d%d)$")
            if sign and hh then
                local off = tonumber(oh) * 3600 + tonumber(om) * 60
                t = sign == "+" and t - off or t + off
            end
        end
        return t
    end
    y, m, d = s:match("^(%d%d%d%d)/(%d%d?)/(%d%d?)")
    if y then return C.utc(y, m, d) end
    -- Numeric day/month: 01/02/2024, 01-02-2024, 01.02.2024
    local a, b, c = s:match("^(%d%d?)[/%.%-](%d%d?)[/%.%-](%d%d%d?%d?)")
    if a then
        c = tonumber(c)
        if c < 100 then c = c + 2000 end
        if order == "dmy" then return C.utc(c, b, a) end
        return C.utc(c, a, b)
    end
    -- Month name forms
    local hh, mi = s:match("(%d%d?):(%d%d)")
    local ampm = lower:match("%d%d?:%d%d%s*([ap])%.?m")
    if hh and ampm then
        hh = tonumber(hh) % 12 + (ampm == "p" and 12 or 0)
    end
    local mon, day, year = s:match("(%a+)%.?%s+(%d%d?)[a-z]*,?%s*(%d%d%d%d)")
    if mon and month_of(mon) then return C.utc(year, month_of(mon), day, hh, mi) end
    day, mon, year = s:match("(%d%d?)[a-z]*%.?%s+(%a+)%.?,?%s+(%d%d%d%d)")
    if mon and month_of(mon) then return C.utc(year, month_of(mon), day, hh, mi) end
    -- "Mar-02-2024", "02-Mar-2024"
    mon, day, year = s:match("(%a+)%-(%d%d?)%-(%d%d%d%d)")
    if mon and month_of(mon) then return C.utc(year, month_of(mon), day) end
    day, mon, year = s:match("(%d%d?)%-(%a+)%-(%d%d%d?%d?)")
    if mon and month_of(mon) then
        year = tonumber(year); if year < 100 then year = year + 2000 end
        return C.utc(year, month_of(mon), day)
    end
    return nil
end

-- Chapter number from a chapter label. Prefers explicit "Chapter 12.5",
-- "Ch. 12", "Episode 3", "#12"; falls back to the last number when the
-- label is just a number. Season-local numbers return nil.
function C.chapter_number(title)
    if not title then return nil end
    local lower = tostring(title):lower()
    if lower:match("season%s*%d") then return nil end
    local n = lower:match("chapter%s*[:#%-]?%s*(%d+%.?%d*)")
        or lower:match("%f[%a]chap%.?%s*(%d+%.?%d*)")
        or lower:match("%f[%a]ch%.?%s*(%d+%.?%d*)")
        or lower:match("episode%s*[:#%-]?%s*(%d+%.?%d*)")
        or lower:match("%f[%a]ep%.?%s*(%d+%.?%d*)")
        or lower:match("#%s*(%d+%.?%d*)")
        or lower:match("^%s*(%d+%.?%d*)%s*$")
        or lower:match("^%s*(%d+%.?%d*)%s*[:%-]")
    if n then
        n = n:gsub("%.$", "")
        return tonumber(n)
    end
    return nil
end

-- Map free-form status text to the contract's status values.
function C.status(s)
    if not s then return "unknown" end
    s = tostring(s):lower()
    if s:find("ongoing", 1, true) or s:find("publishing", 1, true) or s:find("releasing", 1, true)
        or s:find("en curso", 1, true) or s:find("en emisi", 1, true) or s:find("em andamento", 1, true)
        or s:find("en cours", 1, true) or s:find("updating", 1, true) or s:find("laufend", 1, true) then
        return "ongoing"
    end
    if s:find("complet", 1, true) or s:find("finished", 1, true) or s:find("ended", 1, true)
        or s:find("finalizado", 1, true) or s:find("termin", 1, true) or s:find("abgeschlossen", 1, true) then
        return "completed"
    end
    if s:find("hiatus", 1, true) or s:find("on hold", 1, true) or s:find("pausad", 1, true) then return "hiatus" end
    if s:find("cancel", 1, true) or s:find("dropped", 1, true) or s:find("discontinued", 1, true)
        or s:find("abandon", 1, true) then return "cancelled" end
    return "unknown"
end

-- Split "A, B / C" into a trimmed, de-duplicated list.
function C.split(s, sep)
    local out, seen = {}, {}
    if not s then return out end
    for part in tostring(s):gmatch("[^" .. (sep or ",") .. "]+") do
        part = part:gsub("^%s+", ""):gsub("%s+$", "")
        if part ~= "" and not seen[part:lower()] then
            out[#out + 1] = part
            seen[part:lower()] = true
        end
    end
    return out
end

-- Append strings to a list without duplicates (case-insensitive).
function C.add_unique(list, value)
    if not value or value == "" then return list end
    local key = value:lower()
    for _, v in ipairs(list) do if v:lower() == key then return list end end
    list[#list + 1] = value
    return list
end

-- Identify an image by its first bytes. Returns "jpeg"|"png"|"gif"|"webp"|nil.
function C.image_kind(bytes)
    if not bytes or #bytes < 4 then return nil end
    if bytes:sub(1, 3) == "\255\216\255" then return "jpeg" end
    if bytes:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
    if bytes:sub(1, 4) == "GIF8" then return "gif" end
    if bytes:sub(1, 4) == "RIFF" and bytes:sub(9, 12) == "WEBP" then return "webp" end
    return nil
end

return C
