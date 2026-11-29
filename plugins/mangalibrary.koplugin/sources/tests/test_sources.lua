-- Run from an official KOReader Linux runtime (luajit + common + libs):
-- ./luajit /path/to/this/test_sources.lua /path/to/mangalibrary.koplugin
require("setupkoenv")
local base = assert(arg[1], "Pass mangalibrary.koplugin directory")
local wc = dofile(base .. "/sources/weebcentral.lua")
local md = dofile(base .. "/sources/mangadex.lua")
local checks = 0
local function eq(actual, expected)
    assert(actual == expected, tostring(actual) .. " ~= " .. tostring(expected))
    checks = checks + 1
end
local function fails(fn, fragment)
    local ok, err = pcall(fn)
    assert(not ok and tostring(err):find(fragment, 1, true), tostring(err))
    checks = checks + 1
end
local http = { body = "", get = function(self, url) self.url = url; return self.body end }
http.body = [[<article><section><a href="/series/ABC/a-title"><div class="cover">ignored</div><div>A &amp; B</div></a></section></article><button>More</button>]]
local search = wc:search(http, "A&B", 2)
eq(#search.items, 1)
eq(search.items[1].title, "A & B")
eq(search.items[1].url, "https://weebcentral.com/series/ABC/a-title")
eq(search.has_next, true)
eq(http.url:find("offset=32", 1, true) ~= nil, true)
eq(http.url:find("text=A%26B", 1, true) ~= nil, true)
http.body = [[<div x-data="item"><a href="https://weebcentral.com/chapters/CH2"><span class="flex"><span>Chapter 2.5</span><span>yesterday</span></span></a></div><div x-data="item"><a href="/chapters/CH1"><span class="flex"><span>Season 2 Chapter 1</span></span></a></div>]]
local chapters = wc:chapters(http, search.items[1])
eq(#chapters, 2)
eq(chapters[1].number, 2.5)
eq(chapters[2].number, nil)
eq(http.url, "https://weebcentral.com/series/ABC/full-chapter-list")
http.body = [[<img src="/logo.png"><section x-data="scroll"><img src="https://cdn.example.test/first.jpg?a=1&amp;b=2"><div><img src="/advert.png"></div><img src="//cdn.example.test/second.jpg"></section>]]
local pages = wc:pages(http, chapters[1])
eq(#pages, 2)
eq(pages[1].url, "https://cdn.example.test/first.jpg?a=1&b=2")
eq(pages[2].url, "https://cdn.example.test/second.jpg")
eq(pages[1].headers.Referer, "https://weebcentral.com/chapters/CH2")
http.body = "<title>Just a moment...</title><script src='/cdn-cgi/challenge-platform'></script>"
fails(function() wc:search(http, "", 1) end, "Cloudflare")
http.body = "<html>Unexpected markup</html>"
fails(function() wc:pages(http, chapters[1]) end, "no chapter images")

http.json = function(self, url) self.url = url; return self.data end
http.data = { result = "ok", total = 33, data = { { id = "ab-cd", attributes = {title = {["ja-ro"] = "A title"}} } } }
search = md:search(http, "A & B", 1)
eq(search.items[1].title, "A title")
eq(search.has_next, true)
eq(http.url:find("title=A%20%26%20B", 1, true) ~= nil, true)
local calls = 0
http.json = function(_, url)
    calls = calls + 1
    if calls == 1 then
        return {result = "ok", total = 4, data = {
            {id = "a1", attributes = {chapter = "3.5", pages = 2, title = "Title"}},
            {id = "a2", attributes = {chapter = "3", pages = 1, externalUrl = "https://publisher.example"}},
        }}
    end
    eq(url:find("offset=2", 1, true) ~= nil, true)
    return {result = "ok", total = 4, data = {
        {id = "a3", attributes = {pages = 0}},
        {id = "a4", attributes = {chapter = "2", pages = 1}, relationships = {
            {type = "scanlation_group", attributes = {name = "Group"}},
        }},
    }}
end
chapters = md:chapters(http, {id = "abcd"})
eq(calls, 2)
eq(#chapters, 2)
eq(chapters[1].number, 3.5)
eq(chapters[2].title, "Chapter 2 [Group]")
http.json = function(self, url) self.url = url; return self.data end
http.data = {result = "ok", baseUrl = "https://cdn.example.test/token/", chapter = {
    hash = "abcd", dataSaver = {"one.jpg", "two.jpg"}, data = {"one.png", "two.png"},
}}
pages = md:pages(http, {id = "a1"})
eq(#pages, 2)
eq(pages[1].url, "https://cdn.example.test/token/data-saver/abcd/one.jpg")
http.data.chapter.dataSaver = {}
eq(md:pages(http, {id = "a1"})[1].url, "https://cdn.example.test/token/data/abcd/one.png")
http.data = {result = "error"}
fails(function() md:search(http, "", 1) end, "API returned an error")
http.data = {result = "ok", total = 3, data = {}}
fails(function() md:chapters(http, {id = "ab"}) end, "stalled")
print(string.format("Source adapter checks passed: %d", checks))
