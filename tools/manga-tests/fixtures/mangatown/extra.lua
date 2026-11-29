-- MangaTown offline test from live pages recorded 2026-11-29 (trimmed: the
-- chapter list keeps 25 entries, the reader keeps 3 page options). The live
-- smoke (popular -> details -> chapters -> 33 reader pages -> JPEG) passed
-- separately; it needs one request per page, more than live_catalog.lua's cap.
return function(src, T)
    local B, M = "https://www.mangatown.com", "https://m.mangatown.com"
    local http = T.stub({
        [B .. "/directory/0-0-0-0-0-0/1.htm"] = T.read("popular.html"),
        [B .. "/latest/1.htm"] = T.read("latest.html"),
        [B .. "/search?page=1&name=soma&name_method=cw"] = T.read("search.html"),
        [B .. "/manga/shokugeki_no_soma/"] = T.read("details.html"),
        [M .. "/manga/shokugeki_no_soma/c315.3/"] = T.read("reader1.html"),
        [M .. "/manga/shokugeki_no_soma/c315.3/2.html"] = T.read("reader2.html"),
        [M .. "/manga/shokugeki_no_soma/c315.3/3.html"] = T.read("reader2.html"),
    })
    local pop = src:popular(http, 1)
    T.eq(#pop.items, 30, "popular count"); T.eq(pop.has_next, true, "popular next")
    local m = pop.items[1]
    T.eq(m.id, "shokugeki_no_soma"); T.eq(m.title, "Shokugeki no Soma")
    T.check(m.cover_url:match("^https://fmcdn%.mangahere%.com/") and m.cover_headers.Referer, "https cover + referer")
    T.eq(#src:latest(http, 1).items, 30, "latest count")
    local s = src:search(http, "soma", 1)
    T.eq(#s.items, 20, "search count"); T.eq(s.has_next, true, "search next")
    local d = src:details(http, m)
    T.eq(d.title, "Shokugeki no Soma"); T.eq(d.author, "TSUKUDA Yuuto"); T.eq(d.artist, "SAEKI Shun")
    T.eq(d.status, "completed"); T.eq(#d.genres, 8, "genres incl. demographic/type")
    T.check(d.description and d.description:find("Yukihira", 1, true) and not d.description:find("HIDE"), "description")
    local ch = src:chapters(http, m)
    T.eq(#ch, 25, "chapters"); T.eq(ch[1].id, "shokugeki_no_soma/c315.3")
    T.eq(ch[1].title, "Chapter 315.3: Dessert - Le Future"); T.eq(ch[1].number, 315.3)
    T.eq(ch[1].date_upload, T.C.utc(2019, 9, 3), "date Sep 03,2019")
    local pages = src:pages(http, ch[1])
    T.eq(#pages, 3, "one image per reader page")
    T.eq(pages[1].url, "https://zjcdn.mangahere.org/store/manga/12114/315.3/compressed/h20190903_164925_158.jpg")
    T.eq(pages[2].url, "https://zjcdn.mangahere.org/store/manga/12114/315.3/compressed/h20190903_164925_159.jpg")
    T.eq(pages[1].headers.Referer, B .. "/", "image referer")
    T.check(not pcall(src.pages, src, http, { id = "../../etc" }), "reject bad chapter id")
end
