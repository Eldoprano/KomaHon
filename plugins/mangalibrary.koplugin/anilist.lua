-- Optional AniList client. No credentials are persisted or logged here.
-- HTTP contract: http:post_json(url, body_table, headers_table) returns a
-- decoded JSON table or raises. The transport must verify TLS, bound requests,
-- and never log Authorization headers or tokens.
local AniList = {}
local ENDPOINT = "https://graphql.anilist.co"

local function integer(value, minimum, label)
    if type(value) ~= "number" or value ~= value or value < minimum
        or value > 2147483647 or value % 1 ~= 0 then
        error(label .. " must be a whole number between " .. minimum .. " and 2147483647", 3)
    end
    return value
end

local function authenticated(token)
    if type(token) ~= "string" or token == "" or token:find("%s") then
        error("Set a valid AniList access token first", 3)
    end
    return token
end

local function request(http, query, variables, token)
    local headers = { ["Content-Type"] = "application/json", Accept = "application/json" }
    if token then headers.Authorization = "Bearer " .. authenticated(token) end
    -- Do not expose arbitrary transport/server messages: either can echo secrets.
    local ok, response = pcall(http.post_json, http, ENDPOINT,
        { query = query, variables = variables }, headers)
    if not ok then error("AniList request failed; check Wi-Fi, access token, or retry later", 3) end
    if type(response) ~= "table" then error("Invalid AniList response", 3) end
    if type(response.errors) == "table" and next(response.errors) then
        error("AniList rejected the request; check the token and selected manga, or retry later", 3)
    end
    if type(response.data) ~= "table" then error("Missing AniList response data", 3) end
    return response.data
end

-- Return at most 20 { id = number, title = string } matches. The caller must
-- let the user select the right edition; titles are not unique identifiers.
function AniList.search(http, query)
    if type(query) ~= "string" or not query:find("%S") then error("Enter a manga title", 2) end
    local data = request(http, [[query ($search: String!) {
        Page(page: 1, perPage: 20) {
            media(search: $search, type: MANGA) { id title { english romaji native } }
        }
    }]], { search = query })
    if type(data.Page) ~= "table" or type(data.Page.media) ~= "table" then
        error("Invalid AniList search response", 2)
    end
    local results = {}
    for _, media in ipairs(data.Page.media) do
        integer(media.id, 1, "AniList media ID")
        local title
        if type(media.title) == "table" then
            for _, key in ipairs({ "english", "romaji", "native" }) do
                if type(media.title[key]) == "string" and media.title[key] ~= "" then
                    title = media.title[key]
                    break
                end
            end
        end
        results[#results + 1] = { id = media.id, title = title or tostring(media.id) }
    end
    return results
end

-- Return { id, name } for the authenticated account.
function AniList.viewer(http, token)
    authenticated(token)
    local data = request(http, "query { Viewer { id name } }", nil, token)
    if type(data.Viewer) ~= "table" or type(data.Viewer.name) ~= "string" then
        error("Invalid AniList account response", 2)
    end
    integer(data.Viewer.id, 1, "AniList user ID")
    return data.Viewer
end

-- Return { id?, progress, status?, exists }. A missing entry has progress 0.
-- Media.mediaListEntry resolves the token's owner, unlike bare MediaList.
function AniList.progress(http, token, media_id)
    authenticated(token)
    integer(media_id, 1, "AniList media ID")
    local data = request(http, [[query ($id: Int!) {
        Media(id: $id, type: MANGA) { id mediaListEntry { id progress status } }
    }]], { id = media_id }, token)
    if type(data.Media) ~= "table" or data.Media.id ~= media_id then
        error("AniList manga not found", 2)
    end
    local entry = data.Media.mediaListEntry
    -- JSON null is nil or a userdata sentinel with KOReader JSON decoders.
    if entry == nil or type(entry) == "userdata" then
        return { progress = 0, exists = false }
    end
    if type(entry) ~= "table" then error("Invalid AniList list entry", 2) end
    integer(entry.id, 1, "AniList list entry ID")
    integer(entry.progress, 0, "AniList progress")
    if type(entry.status) ~= "string" then error("Invalid AniList list status", 2) end
    return { id = entry.id, progress = entry.progress, status = entry.status, exists = true }
end

-- Explicitly sync a confirmed chapter count, never a page or download count.
-- Returns { id?, progress, status?, exists, updated }. Existing status is kept;
-- new entries are CURRENT. No rounding, completion inference, or blind retries.
-- Read-before-write prevents local decreases; the API has no atomic max update,
-- so simultaneous edits from another client cannot be made race-free.
function AniList.sync(http, token, media_id, chapter)
    integer(chapter, 0, "Chapter progress")
    local current = AniList.progress(http, token, media_id)
    if chapter <= current.progress then
        current.updated = false
        return current
    end
    local query, variables
    if current.exists then
        query = [[mutation ($id: Int!, $progress: Int!) {
            SaveMediaListEntry(id: $id, progress: $progress) { id progress status }
        }]]
        variables = { id = current.id, progress = chapter }
    else
        query = [[mutation ($mediaId: Int!, $progress: Int!) {
            SaveMediaListEntry(mediaId: $mediaId, progress: $progress, status: CURRENT) {
                id progress status
            }
        }]]
        variables = { mediaId = media_id, progress = chapter }
    end
    local entry = request(http, query, variables, token).SaveMediaListEntry
    if type(entry) ~= "table" or entry.progress ~= chapter then
        error("AniList did not confirm the requested progress; refresh before retrying", 2)
    end
    integer(entry.id, 1, "AniList list entry ID")
    return { id = entry.id, progress = entry.progress, status = entry.status, exists = true, updated = true }
end

return AniList
