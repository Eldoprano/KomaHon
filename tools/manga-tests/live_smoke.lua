-- From an official KOReader runtime directory:
-- MANGA_REPO=/path/to/koreader timeout 180 ./luajit \
--   /path/to/koreader/tools/manga-tests/live_smoke.lua [--download-one-page]
-- Default: metadata only. Optional artwork stays in /tmp, never the checkout.
require("setupkoenv")
local repo = assert(os.getenv("MANGA_REPO"), "Set MANGA_REPO to the checkout")
local plugin = repo .. "/plugins/mangalibrary.koplugin/"
local Source = dofile(plugin .. "sources/mangadex.lua")
local Client = dofile(plugin .. "http.lua")
local json = require("dkjson")
local download = arg[1] == "--download-one-page"
assert(not arg[1] or download, "Only --download-one-page is supported")
local report_path = "/tmp/kobo-manga-live-smoke.json"
local report = { started_utc = os.date("!%Y-%m-%dT%H:%M:%SZ"), requests = 0,
    image_download_enabled = download, image_downloaded = false }
local started = os.time()
local function checkpoint(stage)
    report.stage, report.elapsed_seconds = stage, os.time() - started
    local f = assert(io.open(report_path .. ".part", "wb"))
    assert(f:write(json.encode(report, { indent = true })))
    assert(f:close())
    assert(os.rename(report_path .. ".part", report_path))
    print(string.format("[live smoke] %s; requests=%d; elapsed=%ds", stage, report.requests, report.elapsed_seconds))
    io.stdout:flush()
end
local http = Client.new(function(fn)
    assert(report.requests < 6, "Smoke limit: at most six HTTP requests")
    assert(os.time() - started < 120, "Smoke time limit reached")
    report.requests = report.requests + 1
    checkpoint("request " .. report.requests)
    return fn()
end)
checkpoint("starting")
local ok, err = pcall(function()
    local results = Source:search(http, "Yotsuba", 1)
    local manga
    for _, item in ipairs(results.items) do
        if item.title == "Kimi wa Yotsuba no Clover" then manga = item; break end
    end
    assert(manga, "Known smoke-test title absent; no fallback or bulk search attempted")
    report.manga_id, report.manga_title = manga.id, manga.title
    report.search_results = #results.items
    checkpoint("search passed")
    local chapters = Source:chapters(http, manga)
    report.chapter_count = #chapters
    checkpoint("chapters passed")
    assert(chapters[1], "No hosted English chapter available")
    local chapter = chapters[1]
    local pages = Source:pages(http, chapter)
    report.chapter_id, report.discovered_pages = chapter.id, #pages
    checkpoint("page URLs passed")
    if download then
        local Download = dofile(plugin .. "download.lua")
        Download.MAX_SECONDS = 120
        local sample = { id = chapter.id .. "-one-page-smoke",
            title = "ONE PAGE TEST - " .. chapter.title }
        report.archive = Download.run(http, Source.id, manga, sample, { pages[1] }, "/tmp/kobo-manga-live-smoke")
        report.image_downloaded = true
        checkpoint("one-page CBZ passed")
    end
end)
if not ok then
    report.error = tostring(err)
    checkpoint("failed")
    error(err, 0)
end
checkpoint("complete")
print("Report: " .. report_path)
if report.archive then print("One-page archive: " .. report.archive) end
