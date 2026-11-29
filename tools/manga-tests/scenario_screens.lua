-- Synthetic library → screenshots of every main screen.
local Blitbuffer = require("ffi/blitbuffer")
local UIManager = require("ui/uimanager")
local app = PLUGIN.app
local covers = {}
for i = 1, 12 do
    local bb = Blitbuffer.new(200, 290, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.gray(0.1 + (i % 5) * 0.12))
    bb:paintRect(20, 20 + i * 8, 160, 40, Blitbuffer.COLOR_WHITE)
    bb:paintRect(30, 200, 140, 60, Blitbuffer.COLOR_BLACK)
    local p = "/tmp/mangalibrary-shot/cover" .. i .. ".png"
    bb:writePNG(p)
    covers["https://example.org/c" .. i .. ".jpg"] = p
end
app.covers.path = function(_, url) return covers[url] end
app.covers.start = function() end
local titles = { "Frieren: Beyond Journey's End", "Mitsudomoe", "Dungeon Meshi", "Yotsuba&!", "Chainsaw Man",
    "Blue Period", "Witch Hat Atelier", "Vinland Saga", "Oyasumi Punpun", "Kaguya-sama: Love Is War",
    "One Punch-Man", "Spy x Family" }
app.categories = { "Reading", "Plan to read", "Finished" }
local now = os.time()
for i, title in ipairs(titles) do
    local chapters = {}
    for c = 1, 40 + i do
        chapters[#chapters + 1] = { id = "c" .. c, title = "Chapter " .. c .. (c % 7 == 0 and ": A longer chapter title here" or ""),
            number = c, date_upload = now - (60 - c) * 86400 * 3, scanlator = c % 3 == 0 and "Fan Scans" or nil }
    end
    local read, fetched = {}, {}
    for c = 1, (i * 3) % 30 do read["c" .. c] = true end
    for c = 1, #chapters do fetched["c" .. c] = 0 end
    if i <= 4 then fetched["c" .. #chapters] = now - i * 40000; fetched["c" .. (#chapters - 1)] = now - i * 40000 end
    app.library["mangadex:m" .. i] = { source = "mangadex", favorite = true, date_added = now - i * 1000,
        manga = { id = "m" .. i, title = title, cover_url = "https://example.org/c" .. i .. ".jpg",
            author = "Author " .. i, status = i % 3 == 0 and "completed" or "ongoing",
            description = "A synthetic description for " .. title .. ". It is long enough to span a few lines on the e-reader so that the details header shows how text wraps and gets cut with an ellipsis after three lines of text.",
            genres = { "Action", "Adventure", "Fantasy", "Drama" } },
        chapters = chapters, read = read, fetched = fetched, downloads = {},
        categories = i % 3 == 0 and { "Reading" } or (i % 3 == 1 and { "Plan to read" } or {}),
        history = i <= 5 and { chapter_id = "c" .. ((i * 3) % 30 + 1), time = now - i * 7200, page = 5 } or nil,
        bookmarks = { c3 = true } }
end
app.queue.items = {
    { id = "1", status = "downloading", kind = "chapter", done = 7, total = 21, source_id = "mangadex",
      manga = { id = "m1", title = titles[1] }, chapter = { id = "c41", title = "Chapter 41" } },
    { id = "2", status = "queued", kind = "chapter", source_id = "mangadex", message = "Waiting",
      manga = { id = "m1", title = titles[1] }, chapter = { id = "c42", title = "Chapter 42" } },
    { id = "3", status = "failed", kind = "chapter", source_id = "mangadex", error = "HTTP 404 from example.org",
      manga = { id = "m2", title = titles[2] }, chapter = { id = "c9", title = "Chapter 9" } },
    { id = "4", status = "done", kind = "chapter", source_id = "mangadex", path = "/mnt/onboard/Manga/x.cbz",
      manga = { id = "m2", title = titles[2] }, chapter = { id = "c8", title = "Chapter 8" } },
}
app.queue._save = function() end
app.queue.start = function() end
app.queue._schedule = function() end
local function step(name, fn)
    local ok, err = pcall(fn)
    if not ok then print("FAIL " .. name .. ": " .. tostring(err)); io.stdout:flush() return end
    UIManager:forceRePaint()
    shot(name)
end
step("01_library", function() app:showTab("library") end)
step("02_library_cat", function() local s = app:top(); s.cat_index = 2; s:refresh() end)
step("03_library_select", function()
    local s = app:top(); s.cat_index = 1
    s.selected[next(app.library)] = true; s:refresh() end)
step("04_library_list", function() app:setPref("library_display", "list"); app:showTab("library") end)
app:setPref("library_display", "grid")
step("05_updates", function() app:showTab("updates") end)
step("06_history", function() app:showTab("history") end)
step("07_browse_sources", function() app:showTab("browse", { tab = 1 }) end)
step("08_browse_ext", function() local s = app:top(); s.tab = 2; s:refresh() end)
step("09_browse_migrate", function() local s = app:top(); s.tab = 3; s:refresh() end)
step("10_more", function() app:showTab("more") end)
step("11_manga", function() app:showTab("library"); app:open("manga", { entry = app.library["mangadex:m1"] }) end)
step("12_manga_p2", function() local s = app:top(); s:goPage(2) end)
step("13_downloads", function() app:open("downloads") end)
step("14_settings", function() app:open("options", { kind = "settings" }) end)
step("15_library_display", function() app:open("options", { kind = "library_display" }) end)
step("16_categories", function() app:open("categories") end)
step("17_assign", function() app:open("categories", { assign = { app.library["mangadex:m2"] } }) end)
