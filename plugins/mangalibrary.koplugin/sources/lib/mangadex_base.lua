-- MangaDex adapter factory (official public API, contract v2).
-- https://api.mangadex.org/docs/static/api.yaml
-- Base.new{ id=, name=, lang= (contract code), dex_lang= (API code) } returns
-- a source table. `sources/mangadex.lua` is the English instance; the
-- `catalog/mangadex_<lang>.lua` files are the other languages.
local Mi = dofile((debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./") .. "mihon.lua")
local Base = {}
local API = "https://api.mangadex.org"
local SITE = "https://mangadex.org"
Base.VERSION = 3

local function encode(s)
    return (tostring(s):gsub("[^%w%-._~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- MangaDex redirects browser-like User-Agents to a bot challenge ("if this
-- isn't a browser, don't send a browser UA"), for the API, covers and pages.
-- Send an honest client UA everywhere (headers override http.lua's default).
local UA = "KOReader-MangaLibrary/0.2"
local UA_HEADERS = { ["User-Agent"] = UA }
Base.HEADERS = UA_HEADERS

local function get_json(http, url)
    if http.json_opts then return http:json_opts(url, UA_HEADERS) end
    return http:json(url)
end

local function checked(data)
    assert(type(data) == "table" and data.result == "ok", "MangaDex API returned an error")
    return data
end

local function identifier(id)
    assert(type(id) == "string" and id:match("^[%x%-]+$"), "Invalid MangaDex ID")
    return id
end

local function str(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

local function localized(map, lang)
    if type(map) ~= "table" then return nil end
    return str(map[lang]) or str(map.en) or str(map["ja-ro"])
end

local function title(attributes, lang)
    local titles = type(attributes.title) == "table" and attributes.title or {}
    local alts = type(attributes.altTitles) == "table" and attributes.altTitles or {}
    local function alt(code)
        for _, a in ipairs(alts) do
            if type(a) == "table" and str(a[code]) then return a[code] end
        end
    end
    local t = str(titles[lang]) or alt(lang) or str(titles.en) or alt("en") or str(titles["ja-ro"])
    if t then return t end
    local keys = {}
    for k, v in pairs(titles) do if str(v) then keys[#keys + 1] = k end end
    table.sort(keys)
    return keys[1] and titles[keys[1]] or "Untitled"
end

local function cover(manga, size)
    for _, relation in ipairs(manga.relationships or {}) do
        if relation.type == "cover_art" then
            local filename = type(relation.attributes) == "table" and relation.attributes.fileName
            if type(filename) == "string" and filename:match("^[%w._%-]+$") then
                return "https://uploads.mangadex.org/covers/" .. identifier(manga.id) .. "/"
                    .. filename .. (size and ("." .. size .. ".jpg") or "")
            end
            return nil
        end
    end
end

local TAGS = {
    { "Action", "391b0423-d847-456f-aff0-8b0cfc03066b" },
    { "Adventure", "87cc87cd-a395-47af-b27a-93258283bbc6" },
    { "Comedy", "4d32cc48-9f00-4cca-9b5a-a839f0764984" },
    { "Drama", "b9af3a63-f058-46de-a9a0-e0c13906197a" },
    { "Fantasy", "cdc58593-87dd-415e-bbc0-2ec27bf404cc" },
    { "Horror", "cdad7e68-1419-41dd-bdce-27753074a640" },
    { "Isekai", "ace04997-f6bd-436e-b261-779182193d3d" },
    { "Mystery", "ee968100-4191-4968-93d3-f82d72be7e46" },
    { "Psychological", "3b60b75c-a2d7-4860-ab56-05f391bb889c" },
    { "Romance", "423e2eae-a7a2-4a8b-ac03-a8351462d71d" },
    { "Sci-Fi", "256c8bd9-4904-4360-bf4f-508a76d67183" },
    { "Slice of Life", "e5301a23-ebd9-49dd-a0cb-2add944c7fe9" },
    { "Sports", "69964a64-2f90-4d33-beeb-f3ed2875eb4c" },
    { "Thriller", "07251805-a27e-4d59-b488-f0bfbec15168" },
    { "Tragedy", "f8f62932-27da-4fe4-8ee1-6779a8c5edba" },
    { "Boys' Love", "5920b825-4181-4a17-beeb-9918b0ff7a30" },
    { "Girls' Love", "a3c67850-4684-404e-9b7f-c69850ee5da6" },
    { "School Life", "caaa44eb-cd40-4177-b930-79d3ef2afe87" },
    { "Supernatural", "eabc5b4c-6aff-42f3-b657-3e90cbd00b75" },
    { "Martial Arts", "799c202e-7daa-44eb-9cf7-8a3c0441531e" },
    { "Reincarnation", "0bc90acb-ccc1-44ca-a34a-b9f3a73259d0" },
    { "Oneshot", "0234a31e-a729-4e28-9d6a-3f87c4966b9e" },
    { "Long Strip", "3e2b8dae-350e-4ab8-a8ce-016e844b9f0d" },
    { "Full Color", "f5ba408b-0e7a-484d-8d49-4e9125ac96de" },
}

local FILTERS = {
    { key = "sort", name = "Sort", type = "select", default = 1, options = {
        { "Most follows", "followedCount" }, { "Latest upload", "latestUploadedChapter" },
        { "Best match", "relevance" }, { "Highest rating", "rating" },
        { "Recently added", "createdAt" }, { "Title A-Z", "title" }, { "Year", "year" },
    } },
    { key = "rating", name = "Content rating", type = "multi", options = {
        { "Safe", "safe" }, { "Suggestive", "suggestive" }, { "Erotica", "erotica" },
    }, default = { "safe", "suggestive" } },
    { key = "status", name = "Status", type = "select", default = 1, options = {
        { "Any", "" }, { "Ongoing", "ongoing" }, { "Completed", "completed" },
        { "Hiatus", "hiatus" }, { "Cancelled", "cancelled" },
    } },
    { key = "demographic", name = "Demographic", type = "select", default = 1, options = {
        { "Any", "" }, { "Shounen", "shounen" }, { "Shoujo", "shoujo" },
        { "Seinen", "seinen" }, { "Josei", "josei" },
    } },
    { key = "genre", name = "Tags", type = "multi", options = TAGS },
}

local STATUS = { ongoing = "ongoing", completed = "completed", hiatus = "hiatus", cancelled = "cancelled" }
local VALID_SORT = { followedCount = true, latestUploadedChapter = true, relevance = true, rating = true,
    createdAt = true, title = true, year = true }
local VALID_RATING = { safe = true, suggestive = true, erotica = true }

function Base.new(o)
    local S = {
        id = o.id, name = o.name, lang = o.lang, language = o.dex_lang, version = Base.VERSION,
        nsfw = false, base_url = SITE, supports_latest = true,
        icon_url = "https://mangadex.org/favicon.ico",
        description = o.description or ("MangaDex official API, " .. o.name
            .. ". Chapters hosted on MangaDex only; Data Saver images."),
        filters = FILTERS,
    }

    -- One listing request. order = API sort key; extra = extra query string.
    function S:_list(http, page, query, filters)
        filters = filters or {}
        local limit = 32
        local offset = (math.max(1, math.floor(tonumber(page) or 1)) - 1) * limit
        local url = API .. "/manga?limit=" .. limit .. "&offset=" .. offset
            .. "&availableTranslatedLanguage%5B%5D=" .. encode(self.language)
            .. "&includes%5B%5D=cover_art"
        local ratings = {}
        local wanted = filters.rating
        if type(wanted) == "string" then wanted = { wanted } end
        for _, r in ipairs(type(wanted) == "table" and wanted or {}) do
            if VALID_RATING[r] then ratings[#ratings + 1] = r end
        end
        if #ratings == 0 then ratings = { "safe", "suggestive", "erotica" } end
        for _, r in ipairs(ratings) do url = url .. "&contentRating%5B%5D=" .. r end
        if STATUS[filters.status or ""] then url = url .. "&status%5B%5D=" .. filters.status end
        local demo = filters.demographic
        if demo == "shounen" or demo == "shoujo" or demo == "seinen" or demo == "josei" then
            url = url .. "&publicationDemographic%5B%5D=" .. demo
        end
        local tags = filters.genre
        if type(tags) == "string" then tags = { tags } end
        for _, t in ipairs(type(tags) == "table" and tags or {}) do
            if type(t) == "string" and t:match("^[%x%-]+$") then url = url .. "&includedTags%5B%5D=" .. t end
        end
        local sort = VALID_SORT[filters.sort or ""] and filters.sort or nil
        if query and query ~= "" then
            url = url .. "&title=" .. encode(query)
            sort = sort or "relevance"
        end
        sort = sort or "followedCount"
        local dir = (sort == "title") and "asc" or "desc"
        url = url .. "&order%5B" .. sort .. "%5D=" .. dir
        local data = checked(get_json(http, url))
        local items = {}
        for _, manga in ipairs(data.data or {}) do
            items[#items + 1] = { id = manga.id, title = title(manga.attributes or {}, self.language),
                url = SITE .. "/title/" .. identifier(manga.id), cover_url = cover(manga, 256),
                cover_headers = { ["User-Agent"] = UA } }
        end
        return { items = items, has_next = offset + #items < (tonumber(data.total) or 0) }
    end

    function S:search(http, query, page, filters)
        return self:_list(http, page, query, filters)
    end

    function S:popular(http, page)
        return self:_list(http, page, "", { sort = "followedCount" })
    end

    function S:latest(http, page)
        return self:_list(http, page, "", { sort = "latestUploadedChapter" })
    end

    function S:details(http, manga)
        local id = identifier(manga.id)
        local data = checked(get_json(http, API .. "/manga/" .. id
            .. "?includes%5B%5D=cover_art&includes%5B%5D=author&includes%5B%5D=artist"))
        local m = data.data or {}
        local a = m.attributes or {}
        local authors, artists = {}, {}
        for _, rel in ipairs(m.relationships or {}) do
            local name = type(rel.attributes) == "table" and str(rel.attributes.name)
            if name and rel.type == "author" then authors[#authors + 1] = name end
            if name and rel.type == "artist" then artists[#artists + 1] = name end
        end
        local genres = {}
        if str(a.publicationDemographic) then
            genres[1] = a.publicationDemographic:sub(1, 1):upper() .. a.publicationDemographic:sub(2)
        end
        for _, tag in ipairs(a.tags or {}) do
            local name = type(tag.attributes) == "table" and localized(tag.attributes.name, "en")
            if name then genres[#genres + 1] = name end
        end
        return {
            title = title(a, self.language),
            author = #authors > 0 and table.concat(authors, ", ") or nil,
            artist = #artists > 0 and table.concat(artists, ", ") or nil,
            description = localized(a.description, self.language),
            genres = genres,
            status = STATUS[a.status] or "unknown",
            cover_url = cover(m, 512),
            url = SITE .. "/title/" .. id,
            nsfw = a.contentRating == "erotica" or a.contentRating == "pornographic",
        }
    end

    function S:chapters(http, manga)
        local common = Base.common()
        local id = identifier(manga.id)
        local chapters, seen, offset = {}, {}, 0
        -- The API caps a feed page at 500. Fetch every page, and reject a stalled
        -- response rather than looping forever or returning a silently partial list.
        while true do
            local data = checked(get_json(http, API .. "/manga/" .. id .. "/feed?limit=500&offset=" .. offset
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
                    local chapter_number = str(a.chapter)
                    -- Clean, Mihon-like label; the group goes only in `scanlator`.
                    local label
                    if chapter_number and str(a.volume) then
                        label = "Vol. " .. a.volume .. " Ch. " .. chapter_number
                    elseif chapter_number then
                        label = "Chapter " .. chapter_number
                    else
                        label = str(a.volume) and ("Vol. " .. a.volume .. " Oneshot") or "Oneshot"
                    end
                    if str(a.title) then label = label .. ": " .. a.title end
                    local groups = {}
                    for _, relation in ipairs(chapter.relationships or {}) do
                        if relation.type == "scanlation_group" and type(relation.attributes) == "table"
                            and str(relation.attributes.name) then
                            groups[#groups + 1] = relation.attributes.name
                        end
                    end
                    chapters[#chapters + 1] = { id = chapter.id, title = label,
                        url = SITE .. "/chapter/" .. identifier(chapter.id), number = tonumber(chapter_number),
                        date_upload = common.date(str(a.publishAt) or str(a.readableAt) or str(a.createdAt)),
                        scanlator = #groups > 0 and table.concat(groups, " & ") or nil }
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

    function S:pages(http, chapter)
        local data = checked(get_json(http, API .. "/at-home/server/" .. identifier(chapter.id) .. "?forcePort443=true"))
        assert(type(data.baseUrl) == "string" and data.baseUrl:match("^https://"), "Invalid MangaDex image server")
        local c = data.chapter or {}
        assert(type(c.hash) == "string", "Missing MangaDex chapter hash")
        -- Data Saver files are smaller and sufficient for e-ink displays.
        local files, kind = c.dataSaver, "data-saver"
        if type(files) ~= "table" or #files == 0 then files, kind = c.data, "data" end
        assert(type(files) == "table" and #files > 0, "MangaDex chapter has no downloadable pages")
        local pages = {}
        for _, file in ipairs(files) do
            pages[#pages + 1] = { url = data.baseUrl:gsub("/$", "") .. "/" .. kind .. "/" .. encode(c.hash) .. "/" .. encode(file),
                -- The server part changes with every request; the file does not.
                key = kind .. "/" .. c.hash .. "/" .. file,
                headers = { ["User-Agent"] = UA } }
        end
        -- These URLs expire after 15 minutes. Call pages() again on every resume.
        return pages
    end

    -- Mihon (src/all/mangadex): one source per language, name "MangaDex",
    -- SManga.url = "/manga/<uuid>", SChapter.url = "/chapter/<uuid>".
    S.mihon = Mi.simple({ name = "MangaDex", lang = o.lang,
        mpat = "/manga/(%x+%-%x+%-%x+%-%x+%-%x+)/?", mprefix = "/manga/",
        cpat = "/chapter/(%x+%-%x+%-%x+%-%x+%-%x+)/?", cprefix = "/chapter/" })

    return S
end

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local common_mod
function Base.common()
    if not common_mod then common_mod = dofile(HERE .. "common.lua") end
    return common_mod
end

return Base
