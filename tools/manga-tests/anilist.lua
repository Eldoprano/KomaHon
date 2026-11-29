-- Run from repository root: lua tools/manga-tests/anilist.lua
local repo = os.getenv("MANGA_REPO") or "."
local AniList = dofile(repo .. "/plugins/mangalibrary.koplugin/anilist.lua")
local count = 0
local function check(condition, message)
    assert(condition, message)
    count = count + 1
end
local function stub(responses)
    return { calls = {}, post_json = function(self, url, body, headers)
        self.calls[#self.calls + 1] = { url = url, body = body, headers = headers }
        local response = responses[#self.calls]
        assert(response, "Unexpected HTTP request")
        if type(response) == "function" then return response() end
        return response
    end }
end
local function state(progress, status)
    return { data = { Media = { id = 42, mediaListEntry = {
        id = 900, progress = progress, status = status or "CURRENT",
    } } } }
end
local function saved(progress, status)
    return { data = { SaveMediaListEntry = { id = 900, progress = progress, status = status or "CURRENT" } } }
end

local http = stub({ { data = { Page = { media = {
    { id = 42, title = { romaji = "Example" } },
    { id = 43, title = { english = "English", romaji = "Romaji" } },
} } } } })
local results = AniList.search(http, "a manga")
check(results[1].title == "Example" and results[2].title == "English", "Title fallback")
check(http.calls[1].headers.Authorization == nil, "Public search should not send a token")
check(http.calls[1].body.variables.search == "a manga", "GraphQL variables")

http = stub({ { data = { Viewer = { id = 1, name = "Reader" } } } })
check(AniList.viewer(http, "secret").name == "Reader", "Viewer")
check(http.calls[1].headers.Authorization == "Bearer secret", "Bearer header")
check(http.calls[1].url == "https://graphql.anilist.co", "Fixed HTTPS endpoint")

for _, chapter in ipairs({ 5, 10 }) do
    http = stub({ state(10) })
    local result = AniList.sync(http, "secret", 42, chapter)
    check(not result.updated and result.progress == 10 and #http.calls == 1, "Never lower or duplicate progress")
end

http = stub({ state(10, "PAUSED"), saved(11, "PAUSED") })
local result = AniList.sync(http, "secret", 42, 11)
check(result.updated and result.progress == 11 and result.status == "PAUSED", "Raise progress")
check(http.calls[2].body.variables.id == 900, "Update by list entry ID")
check(not http.calls[2].body.query:find("status:"), "Preserve existing list status")
check(http.calls[2].body.variables.progress == 11, "Use exact integer count")

http = stub({ { data = { Media = { id = 42 } } }, saved(1) })
check(AniList.sync(http, "secret", 42, 1).updated, "Create absent entry")
check(http.calls[2].body.variables.mediaId == 42, "Create by media ID")
check(http.calls[2].body.query:find("status: CURRENT"), "New entry stays reading")
http = stub({ { data = { Media = { id = 42 } } } })
check(not AniList.sync(http, "secret", 42, 0).updated and #http.calls == 1, "Zero creates nothing")

for _, chapter in ipairs({ -1, 1.5, "2", math.huge, 2147483648 }) do
    http = stub({})
    check(not pcall(AniList.sync, http, "secret", 42, chapter) and #http.calls == 0,
        "Reject ambiguous/invalid count before any request")
end
http = stub({ state("unknown") })
check(not pcall(AniList.sync, http, "secret", 42, 2) and #http.calls == 1, "Bad remote progress cannot overwrite")
http = stub({ { errors = { { message = "secret" } }, data = {} } })
local ok, err = pcall(AniList.viewer, http, "secret")
check(not ok and not err:find("secret"), "GraphQL errors do not echo secrets")
http = stub({ function() error("Authorization: Bearer secret") end })
ok, err = pcall(AniList.viewer, http, "secret")
check(not ok and not err:find("secret"), "Transport errors do not echo secrets")
http = stub({})
check(not pcall(AniList.viewer, http, "secret\nInjected") and #http.calls == 0, "Reject header injection")
http = stub({ state(1), saved(1) })
check(not pcall(AniList.sync, http, "secret", 42, 2), "Unconfirmed mutation is not success")
print("AniList tests passed: " .. count .. " checks")
