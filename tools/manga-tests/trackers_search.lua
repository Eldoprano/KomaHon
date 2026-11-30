-- Tracker search with simpler forms (trackers/common.lua search_forms and
-- search_any, trackers/init.lua search and otherTitles, ui/tracking.lua
-- bind): a title the tracker does not know is searched again without its
-- article, subtitle and punctuation, under the manga's other titles and by
-- its last words, and the first form with results is shown, saying which.
-- Mocked HTTP. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "trackers-search")
local app, check = H.app, H.check
local json = require("dkjson")
local Trackers = dofile(app.HERE .. "trackers/init.lua")
local C = Trackers.common

local function forms(query, others) return table.concat(C.search_forms(query, others), "|") end
check(forms("The Helpful Fox Senko-san") == "The Helpful Fox Senko-san|Helpful Fox Senko-san|Helpful Fox Senko san|Fox Senko-san|Senko-san",
    "article, punctuation, last words, longest word: " .. forms("The Helpful Fox Senko-san"))
check(forms("Re:Zero - Starting Life in Another World") == "Re:Zero - Starting Life in Another World|Re:Zero|Re Zero|Re Zero   Starting Life in Another World"
    or forms("Re:Zero - Starting Life in Another World"):find("|Re:Zero|", 1, true), "the part before a dash")
check(forms("Frieren: Beyond Journey's End"):find("|Frieren|", 1, true) or forms("Frieren: Beyond Journey's End"):match("|Frieren$"),
    "the part before a colon: " .. forms("Frieren: Beyond Journey's End"))
check(forms("A Silent Voice (Koe no Katachi)"):find("|Silent Voice|", 1, true), "leading 'A' and the bracketed part dropped")
check(forms("Berserk") == "Berserk", "one plain word: nothing simpler")
check(forms("id:100584") == "id:100584" and forms("  id: 7 ") == "id: 7", "an id is looked up as it is")
check(forms("Senko-san", { "Sewayaki Kitsune no Senko-san", "senko-san", 5 }) == "Senko-san|Senko san|Sewayaki Kitsune no Senko-san",
    "other titles after the simpler forms, no doubles")
check(#C.search_forms("The One: Two - Three (Four) and a very long title here", { "a1", "b2", "c3", "d4", "e5", "f6" }) <= C.MAX_SEARCH_FORMS,
    "never more than MAX_SEARCH_FORMS requests")
check(forms("Théâtre: 東京") == "Théâtre: 東京|Théâtre|Théâtre 東京", "other scripts are kept whole")
check(forms("Frieren: Beyond Journey's End"):find("|Frieren Beyond Journeys End", 1, true), "an apostrophe leaves no gap")
check(forms("") == "" and forms(nil) == "", "nothing to search")

check(C.slug_title("/title/524v9-sewayaki-kitsune-no-senko-san") == "sewayaki kitsune no senko san", "title from an address")
check(C.slug_title("https://example.org/manga/happening-english-368645-1979242.html") == "happening english", "ids and the ending dropped")
check(C.slug_title("/manga/c3295871-b930-4ee3-ac0f-ff7102ecec4e") == nil and C.slug_title("/g/516946/") == nil
    and C.slug_title(nil) == nil, "an id is not a title")

-- search_any: first form with results; errors after the first form end it.
local asked = {}
local function finder(known)
    return function(form)
        asked[#asked + 1] = form
        if known[form] == "error" then error("rate limit", 0) end
        return known[form] or {}
    end
end
local results, used = C.search_any(finder({ b = { 1 }, c = { 2 } }), { "a", "b", "c" })
check(#results == 1 and used == "b" and #asked == 2, "stops at the first form that finds any")
asked = {}
results, used = C.search_any(finder({ b = "error", c = { 2 } }), { "a", "b", "c" })
check(#results == 0 and used == nil and #asked == 2, "an error on a later form ends the search quietly")
check(not pcall(C.search_any, finder({ a = "error" }), { "a", "b" }), "an error on the first form is raised")

-- A library manga whose tracker knows only the romaji title.
local entry = { source = "suwayomi:1", favorite = true, read = {}, fetched = {}, downloads = {}, chapters = {},
    manga = { id = "/title/524v9-sewayaki-kitsune-no-senko-san", title = "The Helpful Fox Senko-san",
        url = "https://example.org/title/524v9-sewayaki-kitsune-no-senko-san" },
    trackers = { kitsu = { remote_id = 9, title = "Sewayaki Kitsune no Senko-san" }, anilist = { title = "ignored for itself" } } }
app.library["suwayomi:1:" .. entry.manga.id] = entry
local others = Trackers.otherTitles(entry, "anilist")
check(#others == 2 and others[1] == "Sewayaki Kitsune no Senko-san" and others[2] == "sewayaki kitsune no senko san",
    "other titles: the other tracker's, the address's")
entry.manga.alt_titles = { "世話やきキツネの仙狐さん" }
check(Trackers.otherTitles(entry, "anilist")[1] == "世話やきキツネの仙狐さん", "alternative titles first")
entry.manga.alt_titles = nil
entry.trackers = nil

-- AniList as it answers: nothing for the English title, one hit for "Senko-san".
local searched = {}
local MEDIA = { id = 100584, title = { romaji = "Sewayaki Kitsune no Senko-san" }, format = "MANGA", chapters = 93,
    siteUrl = "https://anilist.co/manga/100584" }
local known = { ["senko-san"] = true, ["sewayaki kitsune no senko san"] = true }
app.http_direct = { request = function(_, req)
    check(tostring(req.url):find("graphql.anilist.co", 1, true), "only AniList is asked: " .. tostring(req.url))
    local body = json.decode(req.body)
    local q = body.variables.search
    searched[#searched + 1] = q
    local text = json.encode({ data = { Page = { media = known[q:lower()] and { MEDIA } or {} } } })
    if req.full then return { body = text, code = 200, headers = {} } end
    return text
end }
local list, form = Trackers.search(app.http_direct, "anilist", {}, "The Helpful Fox Senko-san", Trackers.otherTitles(entry, "anilist"))
check(#list == 1 and list[1].title == "Sewayaki Kitsune no Senko-san", "found under a simpler form")
check(form == "sewayaki kitsune no senko san" and searched[1] == "The Helpful Fox Senko-san" and #searched == 4,
    "the full title first, then simpler forms, stopping at the first hit: " .. table.concat(searched, " | "))
searched = {}
list, form = Trackers.search(app.http_direct, "anilist", {}, "Senko-san", {})
check(#list == 1 and form == "Senko-san" and #searched == 1, "a title that is found is searched once")
check(not pcall(Trackers.search, app.http_direct, "anilist", {}, "  ", {}), "an empty search is refused")

-- The tracking sheet: the result list says which form matched.
app.settings:saveSetting("trackers", { anilist = { token = "aaaaaaaaaaaaaaaaaaaa.eyJleHAiOjE4MDAwMDAwMDB9.signature_part", user_id = 7 } })
local menu_title, menu_items, messages
app.input = function(_, _, default, cb) cb(default) end
app.menu = function(_, title, items) menu_title, menu_items = title, items end
app.message = function(_, text) messages = text end
app:open("tracking", { entry = entry })
local sheet = app:top()
searched = {}
sheet:bind(Trackers.get("anilist"))
check(menu_items and #menu_items == 1 and menu_items[1].text:find("Sewayaki Kitsune no Senko-san", 1, true), "the sheet lists the hit")
check(menu_title:find('Nothing for "The Helpful Fox Senko-san"', 1, true) and menu_title:find('Results for "sewayaki kitsune no senko san"', 1, true),
    "and says which form found it: " .. tostring(menu_title))
menu_title, menu_items = nil, nil
app.input = function(_, _, _, cb) cb("Senko-san") end
sheet:bind(Trackers.get("anilist"))
check(menu_title == "Choose the matching entry" and #menu_items == 1, "found as typed: the plain heading")
menu_title, menu_items = nil, nil
app.input = function(_, _, _, cb) cb("Zzzz Qqqq") end
sheet:bind(Trackers.get("anilist"))
check(menu_items and #menu_items == 1, "an unknown typed title still falls back to the manga's address title")
entry.manga.url, entry.manga.id = nil, "x1"
menu_title, menu_items, messages = nil, nil, nil
sheet:bind(Trackers.get("anilist"))
check(not menu_items and messages == "No results on AniList", "nothing under any form: said so")

print("trackers_search: " .. H.count .. " checks passed")
os.exit(0)
