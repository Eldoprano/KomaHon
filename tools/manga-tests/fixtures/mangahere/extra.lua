-- MangaHere/MangaFox engine (sources/lib/foxbase.lua): licensed titles, filters,
-- id validation. The recorded replay covers the normal reading path.
return function(src, T)
    local desktop = T.read("05.html")
    local licensed = T.read("licensed_mobile.html")
    -- A licensed series keeps its desktop chapter list, but the mobile title
    -- page says it was removed: chapters() must return an empty list.
    local http = T.stub({
        ["https://www.mangahere.cc/manga/black_clover/"] = desktop,
        ["https://m.mangahere.cc/manga/black_clover/"] = licensed,
    })
    local ch = src:chapters(http, { id = "black_clover" })
    T.eq(#ch, 0, "licensed series has no readable chapters")
    -- pages() on a licensed roll page explains why instead of a generic error.
    http = T.stub({ ["https://m.mangahere.cc/roll_manga/black_clover/c392/1.html"] =
        "<html><body>has been licensed, it is not available in MangaHere.</body></html>" })
    local ok, err = pcall(src.pages, src, http, { id = "black_clover/c392/1.html" })
    T.check(not ok and tostring(err):find("licensed", 1, true), "licensed pages error: " .. tostring(err))
    -- Roll pages need the readway=2 cookie (all images in one request).
    local seen_headers
    http = T.stub({})
    function http:get(_, headers)
        seen_headers = headers
        return [[<section id="viewer"><img data-original="//zjcdn.mangahere.org/store/manga/1/1.0/compressed/a.jpg">
            <img data-original="//zjcdn.mangahere.org/store/manga/1/1.0/compressed/a.jpg"><img src="/logo.png"></section>]]
    end
    local pages = src:pages(http, { id = "black_clover/c392/1.html" })
    T.eq(#pages, 1, "de-duplicated store images only")
    T.eq(pages[1].url, "https://zjcdn.mangahere.org/store/manga/1/1.0/compressed/a.jpg")
    T.check(seen_headers.Cookie:find("readway=2", 1, true), "roll reader cookie")
    T.check(pages[1].headers.Referer, "image Referer")
    -- Search URL with sanitised filters.
    local url
    function http:get(u) url = u; return "<html></html>" end
    src:search(http, "", 2, { type = "2", status = "9", genre = { "1", "x", "4" } })
    T.eq(url, "https://www.mangahere.cc/search?page=2&title=&type=2&st=0&genres=1%2C4&nogenres=&sort=&stype=1")
    src:latest(http, 3)
    T.eq(url, "https://www.mangahere.cc/directory/3.htm?latest")
    -- Path traversal and foreign ids are rejected.
    T.check(not pcall(src.pages, src, http, { id = "../../etc/passwd.html" }), "reject traversal chapter id")
    T.check(not pcall(src.chapters, src, http, { id = "a/b" }), "reject bad manga id")
end
