-- Run with KOReader's LuaJIT from its runtime directory after require('setupkoenv').
-- Set MANGA_REPO to the checkout path. No network or downloaded artwork is used.
local repo = assert(os.getenv("MANGA_REPO"), "Set MANGA_REPO to the checkout path")
local Weeb = dofile(repo .. "/plugins/mangalibrary.koplugin/sources/weebcentral.lua")
local Dex = dofile(repo .. "/plugins/mangalibrary.koplugin/sources/mangadex.lua")
local count = 0
local function check(value, message)
    assert(value, message)
    count = count + 1
end
local function stub(responses)
    local http = { calls = {} }
    function http:get(url, headers)
        self.calls[#self.calls + 1] = { url = url, headers = headers }
        return assert(responses[#self.calls], "Unexpected request")
    end
    http.json = http.get
    return http
end

local http = stub({ [[<article><section>
<a href="/series/ABC123/a-title"><picture><source srcset="//cdn.test/small.jpg 1x, //cdn.test/large.jpg 2x"></picture><div>A &amp; B</div></a>
<a href="/series/ABC123/a-title"><div>Duplicate</div></a>
</section></article><button>More</button>]] })
local result = Weeb:search(http, "a-b!", 2)
check(#result.items == 1 and result.items[1].title == "A & B", "Weeb search deduplication and entities")
check(result.items[1].url == "https://weebcentral.com/series/ABC123/a-title", "Relative series URL")
check(result.items[1].cover_url == "https://cdn.test/normal.jpg", "WeebCentral cover thumbnail")
check(result.has_next and http.calls[1].url:find("offset=32", 1, true), "Search pagination")
check(http.calls[1].url:find("text=a%20b", 1, true), "Search sanitisation and encoding")
http = stub({ [[<div x-data="chapters"><a href="/chapters/CH1"><span class="flex"><span>Chapter 12.5</span></span></a>
<a href="/chapters/CH2"><span class="flex"><span>Season 2 Chapter 1</span></span></a>
<a href="/chapters/CH1"><span>Duplicate</span></a></div>]] })
local chapters = Weeb:chapters(http, result.items[1])
check(#chapters == 2 and chapters[1].number == 12.5 and chapters[2].number == nil, "Chapter IDs and ambiguous season numbering")
check(http.calls[1].url == "https://weebcentral.com/series/ABC123/full-chapter-list", "Chapter endpoint")
http = stub({ [[<section x-data="scroll()"><img src="//cdn.example.test/page1.jpg?a=1&amp;b=2">
<div><img src="/decoration.png"></div><img src="/page2.png"></section>]] })
local pages = Weeb:pages(http, chapters[1])
check(#pages == 2 and pages[1].url == "https://cdn.example.test/page1.jpg?a=1&b=2", "Direct image selection and URL entities")
check(pages[2].url == "https://weebcentral.com/page2.png", "Root-relative image")
check(pages[1].headers.Referer == "https://weebcentral.com/chapters/CH1", "Image Referer")
http = stub({ [[<div x-data="chapters">
<a href="/chapters/EG234"><span class="flex"><span>Egg 234</span></span></a>
<a href="/chapters/EG235"><span class="flex"><span>Egg 235</span></span></a>
<a href="/chapters/EG1"><span class="flex"><span>Egg 1</span></span></a>
<a href="/chapters/EG232H"><span class="flex"><span>Egg 232.5</span></span></a>
<a href="/chapters/ACT2"><span class="flex"><span>Act 2</span></span></a>
</div>]] })
chapters = Weeb:chapters(http, result.items[1])
check(#chapters == 5 and chapters[1].number == 234 and chapters[2].number == 235
    and chapters[3].number == 1 and chapters[4].number == 232.5
    and chapters[5].number == 2,
    "Named chapter numbers, including Mitsudomoe Egg labels")
for _, body in ipairs({ "Just a moment", "Sorry, you have been blocked", '<script src="challenge-platform"></script>' }) do
    local ok, err = pcall(Weeb.search, Weeb, stub({ body }), "", 1)
    check(not ok and err:find("Cloudflare", 1, true), "Explicit browser-challenge limitation")
end
check(not pcall(Weeb.pages, Weeb, stub({ "<section></section>" }), chapters[1]), "Empty pages is an error")
check(not pcall(Weeb.chapters, Weeb, stub({}), { id = "../../bad" }), "Reject invalid IDs")

local id = "a1c7c817-4e59-43b7-9365-09675a149a6f"
http = stub({ { result = "ok", total = 33, data = {
    { id = id, attributes = { title = { ["ja-ro"] = "Example" } },
      relationships = { { type = "cover_art", attributes = { fileName = "cover.jpg" } } } },
} } })
result = Dex:search(http, "A & B", 1)
check(result.items[1].title == "Example" and result.has_next, "MangaDex title fallback and pagination")
check(result.items[1].cover_url == "https://uploads.mangadex.org/covers/" .. id .. "/cover.jpg.256.jpg", "MangaDex cover thumbnail")
check(http.calls[1].url:find("title=A%20%26%20B", 1, true), "MangaDex search encoding")
local chapter_id = "d1c7c817-4e59-43b7-9365-09675a149a6f"
local row = { id = chapter_id, attributes = { chapter = "2.5", title = "Example", pages = 2 },
    relationships = { { type = "scanlation_group", attributes = { name = "Group" } } } }
http = stub({ { result = "ok", total = 5, data = { row } },
    { result = "ok", total = 5, data = {
        row,
        { id = id, attributes = { pages = 1, externalUrl = "https://example.test" } },
        { id = id, attributes = { pages = 0 } },
        { id = id, attributes = { pages = 1, isUnavailable = true } },
    } } })
chapters = Dex:chapters(http, { id = id })
check(#chapters == 1 and chapters[1].number == 2.5, "MangaDex deduplication and hosted/available filtering")
check(chapters[1].title == "Chapter 2.5: Example [Group]", "MangaDex chapter labels")
check(http.calls[2].url:find("offset=1", 1, true), "Feed follows actual count")
check(not pcall(Dex.chapters, Dex, stub({ { result = "ok", total = 1, data = {} } }), { id = id }), "Stalled feed errors")
http = stub({ { result = "ok", baseUrl = "https://images.example.test/", chapter = {
    hash = "abc", dataSaver = { "one.jpg", "two.png" }, data = { "large.jpg" },
} } })
pages = Dex:pages(http, { id = chapter_id })
check(#pages == 2 and pages[1].url == "https://images.example.test/data-saver/abc/one.jpg", "Prefer Data Saver")
http = stub({ { result = "ok", baseUrl = "https://images.example.test", chapter = {
    hash = "abc", dataSaver = {}, data = { "large image.jpg" },
} } })
check(Dex:pages(http, { id = chapter_id })[1].url == "https://images.example.test/data/abc/large%20image.jpg", "Full-size fallback and path escaping")
check(not pcall(Dex.search, Dex, stub({ { result = "error" } }), "", 1), "Reject API errors")
check(not pcall(Dex.pages, Dex, stub({}), { id = "../../bad" }), "Reject invalid MangaDex IDs")
print("Native source tests passed: " .. count .. " checks")
