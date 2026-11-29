-- Native Lua adaptation of Keiyoushi's WeebCentral extension (Apache-2.0).
-- See NOTICE.md in this directory. This module does not execute Android APKs.
local htmlparser = require("htmlparser")
local util = require("util")

local Source = { id = "weebcentral", name = "WeebCentral (English, experimental)" }
local BASE = "https://weebcentral.com"
local HEADERS = { ["Referer"] = BASE .. "/" }

local function encode(s)
    return (s:gsub("[^%w%-._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function absolute(url)
    url = util.htmlEntitiesToUtf8(url or "")
    if url:match("^https://") then return url end
    if url:match("^//") then return "https:" .. url end
    if url:match("^/[^/]") then return BASE .. url end
    error("WeebCentral returned an invalid URL")
end

local function text(node)
    return util.htmlEntitiesToUtf8(node:getcontent():gsub("<[^>]*>", " "))
        :gsub("%s+", " "):match("^%s*(.-)%s*$")
end

local function parse(body)
    if body:find("cf%-challenge") or body:find("challenge%-platform")
        or body:find("Sorry, you have been blocked", 1, true)
        or body:find("Just a moment", 1, true) then
        error("WeebCentral is blocking this connection (Cloudflare). "
            .. "The Kobo cannot solve browser challenges. Try another native source or a companion server.")
    end
    -- Full chapter lists may contain thousands of elements. Bound parsing by
    -- response size; the networking layer also caps response bytes and time.
    return htmlparser.parse(body, math.min(#body + 1, 250000))
end

local numbered_labels = {
    act = true, battle = true, case = true, egg = true, episode = true,
    knot = true, lesson = true,
}

local function chapter_number(title)
    local lower = title:lower()
    -- A season-local chapter number is not a global reading position.
    if lower:match("season%s*%d") or title:match("[Ss]%s*%d") then return nil end
    local number = lower:match("chapter%s+(%d+%.?%d*)")
    if number then return tonumber(number) end
    -- Some series name their chapters "Egg 234", "Act 60", etc. The
    -- previous Chapter-only parser reversed these lists and chose the latest.
    local label, value = lower:match("^%s*(%a+)%s+(%d+%.?%d*)%s*$")
    if numbered_labels[label] then return tonumber(value) end
    return nil
end

function Source:search(http, query, page)
    page = math.max(1, math.floor(tonumber(page) or 1))
    query = (query or ""):gsub("[!#:(),%-]", " "):match("^%s*(.-)%s*$")
    local url = BASE .. "/search/data?text=" .. encode(query)
        .. "&sort=" .. encode(query == "" and "Popularity" or "Best Match")
        .. "&order=Descending&official=Any&anime=Any&adult=Any"
        .. "&limit=32&offset=" .. ((page - 1) * 32) .. "&display_mode=Full%20Display"
    local root = parse(http:get(url, HEADERS))
    local items, seen = {}, {}
    for _, node in ipairs(root:select("article > section > a")) do
        local href = node.attributes.href or ""
        local id = href:match("/series/([%w_-]+)")
        if id and not seen[id] then
            local title
            for _, div in ipairs(node:select("div")) do
                if not div.attributes.class then title = text(div) end
            end
            title = title or text(node)
            if title ~= "" then
                local cover_url
                local source = node:select("source")[1]
                local image = node:select("img")[1]
                local raw = source and source.attributes.srcset or image and image.attributes.src
                if raw then
                    raw = raw:match("^%s*([^,%s]+)")
                    if raw then
                        raw = raw:gsub("small", "normal")
                        local ok, resolved = pcall(absolute, raw)
                        if ok then cover_url = resolved end
                    end
                end
                items[#items + 1] = { id = id, title = title, url = absolute(href),
                    cover_url = cover_url }
                seen[id] = true
            end
        end
    end
    return { items = items, has_next = #root:select("button") > 0 }
end

function Source:chapters(http, manga)
    local id = manga.id or (manga.url or ""):match("/series/([%w_-]+)")
    assert(id and id:match("^[%w_-]+$"), "Invalid WeebCentral series ID")
    local root = parse(http:get(BASE .. "/series/" .. id .. "/full-chapter-list", HEADERS))
    local chapters, seen = {}, {}
    for _, node in ipairs(root:select("div[x-data] > a")) do
        local href = node.attributes.href or ""
        local chapter_id = href:match("/chapters/([%w_-]+)")
        if chapter_id and not seen[chapter_id] then
            local label = node:select("span.flex > span")[1]
            local title = label and text(label) or text(node)
            chapters[#chapters + 1] = {
                id = chapter_id, title = title, url = absolute(href), number = chapter_number(title),
            }
            seen[chapter_id] = true
        end
    end
    if #chapters == 0 then error("WeebCentral returned no readable chapters; the site may have changed or blocked this request.") end
    return chapters
end

function Source:pages(http, chapter)
    local id = chapter.id or (chapter.url or ""):match("/chapters/([%w_-]+)")
    assert(id and id:match("^[%w_-]+$"), "Invalid WeebCentral chapter ID")
    local chapter_url = BASE .. "/chapters/" .. id
    local root = parse(http:get(chapter_url .. "/images?is_prev=False&reading_style=long_strip", HEADERS))
    local pages = {}
    for _, section in ipairs(root:select("section[x-data]")) do
        if (section.attributes["x-data"] or ""):find("scroll", 1, true) then
            for _, img in ipairs(section:select("img")) do
                -- Match the extension's direct-child selector, excluding decorations.
                if img.parent == section and img.attributes.src then
                    pages[#pages + 1] = { url = absolute(img.attributes.src), headers = {
                        ["Referer"] = chapter_url, ["Accept"] = "image/jpeg,image/png,image/webp,*/*",
                    } }
                end
            end
        end
    end
    if #pages == 0 then error("WeebCentral returned no chapter images; the site may have changed or blocked this request.") end
    return pages
end

return Source
