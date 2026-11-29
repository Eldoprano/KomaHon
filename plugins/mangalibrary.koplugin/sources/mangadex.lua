-- Official public API: https://api.mangadex.org/docs/static/api.yaml
local Source = { id = "mangadex", name = "MangaDex (English)", language = "en" }
local API = "https://api.mangadex.org"

local function encode(s)
    return (s:gsub("[^%w%-._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local function checked(data)
    assert(type(data) == "table" and data.result == "ok", "MangaDex API returned an error")
    return data
end

local function identifier(id)
    assert(type(id) == "string" and id:match("^[%x%-]+$"), "Invalid MangaDex ID")
    return id
end

local function title(attributes)
    local titles = attributes.title or {}
    if titles.en then return titles.en end
    if titles["ja-ro"] then return titles["ja-ro"] end
    local keys = {}
    for lang in pairs(titles) do keys[#keys + 1] = lang end
    table.sort(keys)
    return keys[1] and titles[keys[1]] or "Untitled"
end

function Source:search(http, query, page)
    local limit = 32
    local offset = (math.max(1, math.floor(tonumber(page) or 1)) - 1) * limit
    local url = API .. "/manga?limit=" .. limit .. "&offset=" .. offset
        .. "&availableTranslatedLanguage%5B%5D=" .. encode(self.language)
        .. "&includes%5B%5D=cover_art"
        .. "&contentRating%5B%5D=safe&contentRating%5B%5D=suggestive&contentRating%5B%5D=erotica"
    if query and query ~= "" then url = url .. "&title=" .. encode(query)
    else url = url .. "&order%5BfollowedCount%5D=desc" end
    local data = checked(http:json(url))
    local items = {}
    for _, manga in ipairs(data.data or {}) do
        local cover_url
        for _, relation in ipairs(manga.relationships or {}) do
            if relation.type == "cover_art" then
                local filename = relation.attributes and relation.attributes.fileName
                if type(filename) == "string" and filename:match("^[%w._%-]+$") then
                    cover_url = "https://uploads.mangadex.org/covers/"
                        .. identifier(manga.id) .. "/" .. filename .. ".256.jpg"
                end
                break
            end
        end
        items[#items + 1] = { id = manga.id, title = title(manga.attributes or {}),
            url = "https://mangadex.org/title/" .. identifier(manga.id),
            cover_url = cover_url }
    end
    return { items = items, has_next = offset + #items < (tonumber(data.total) or 0) }
end

function Source:chapters(http, manga)
    local id = identifier(manga.id)
    local chapters, seen, offset = {}, {}, 0
    -- The API caps a feed page at 500. Fetch every page, and reject a stalled
    -- response rather than looping forever or returning a silently partial list.
    while true do
        local data = checked(http:json(API .. "/manga/" .. id .. "/feed?limit=500&offset=" .. offset
            .. "&translatedLanguage%5B%5D=" .. encode(self.language)
            .. "&order%5Bchapter%5D=desc&order%5Bvolume%5D=desc"
            .. "&includes%5B%5D=scanlation_group&includeEmptyPages=0&includeFuturePublishAt=0"
            .. "&includeExternalUrl=0&includeUnavailable=0"))
        local rows = data.data or {}
        for _, chapter in ipairs(rows) do
            local a = chapter.attributes or {}
            if not seen[chapter.id] and (tonumber(a.pages) or 0) > 0
                and not a.isUnavailable and (type(a.externalUrl) ~= "string" or a.externalUrl == "") then
                -- JSON libraries represent null as nil, userdata or a sentinel
                -- table. One-shots commonly have null chapter and title fields.
                local chapter_number = type(a.chapter) == "string" and a.chapter or nil
                local label = chapter_number and ("Chapter " .. chapter_number) or "Oneshot"
                if type(a.title) == "string" and a.title ~= "" then label = label .. ": " .. a.title end
                for _, relation in ipairs(chapter.relationships or {}) do
                    if relation.type == "scanlation_group" and relation.attributes and relation.attributes.name then
                        label = label .. " [" .. relation.attributes.name .. "]"
                        break
                    end
                end
                chapters[#chapters + 1] = { id = chapter.id, title = label,
                    url = "https://mangadex.org/chapter/" .. identifier(chapter.id), number = tonumber(chapter_number) }
                seen[chapter.id] = true
            end
        end
        offset = offset + #rows
        print(string.format("[MangaDex] chapter metadata %d/%d", offset, tonumber(data.total) or offset))
        io.stdout:flush()
        if offset >= (tonumber(data.total) or offset) then break end
        assert(#rows > 0 and offset < 10000, "MangaDex chapter feed stalled or exceeded the API pagination limit")
    end
    return chapters
end

function Source:pages(http, chapter)
    local data = checked(http:json(API .. "/at-home/server/" .. identifier(chapter.id) .. "?forcePort443=true"))
    assert(type(data.baseUrl) == "string" and data.baseUrl:match("^https://"), "Invalid MangaDex image server")
    local c = data.chapter or {}
    assert(type(c.hash) == "string", "Missing MangaDex chapter hash")
    -- Data Saver files are smaller and sufficient for the Kobo Glo display.
    local files, kind = c.dataSaver, "data-saver"
    if type(files) ~= "table" or #files == 0 then files, kind = c.data, "data" end
    assert(type(files) == "table" and #files > 0, "MangaDex chapter has no downloadable pages")
    local pages = {}
    for _, file in ipairs(files) do
        pages[#pages + 1] = { url = data.baseUrl:gsub("/$", "") .. "/" .. kind .. "/" .. encode(c.hash) .. "/" .. encode(file) }
    end
    -- These URLs expire after 15 minutes. Call pages() again on every resume.
    return pages
end

return Source
