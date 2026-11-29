-- MangaBox (sources/lib/mangabox.lua) behaviour not covered by the replay:
-- filter URLs for both layouts, search normalisation, CDN fallbacks.
return function(src, T)
    local B = "https://www.manganato.gg"
    T.eq(src.normalize("Tales of Démons & Gods!"), "tales_of_demons_gods", "change_alias port")
    local seen = {}
    local http = T.stub({})
    function http:get(url) seen[#seen + 1] = url; return "<html></html>" end
    src:search(http, "", 2, { sort = "newest", status = "completed", genre = "action" })
    T.eq(seen[#seen], B .. "/genre/action?filter=2&page=2", "legacy filter id")
    src:search(http, "", 1, { genre = "bogus" })
    T.eq(seen[#seen], B .. "/manga-list/hot-manga?page=1", "invalid filter falls back to popular")
    local kakalot = T.stub({})
    local modern = dofile(debug.getinfo(1, "S").source:sub(2):match("(.*/)") .. "../../../../plugins/mangalibrary.koplugin/catalog/mangakakalot.lua")
    function kakalot:get(url) seen[#seen + 1] = url; return "<html></html>" end
    modern:search(kakalot, "", 1, { sort = "rating", status = "ongoing", genre = "romance" })
    T.eq(seen[#seen], "https://www.mangagoku.com/search?status=ongoing&genres=romance&sort=rating&page=1", "modern filters")
    modern:search(kakalot, "", 3, { sort = "latest" })
    T.eq(seen[#seen], "https://www.mangagoku.com/manga-list/latest-manga?page=3", "modern latest sort")
    local page = [[<script>var cdns = ["https:\/\/img-r1.cdn.test\/","https:\/\/img-r2.cdn.test\/"];
        var backupImage = ["https:\/\/bk.cdn.test\/"]; var chapterImages = ["a\/1\/0.webp","a\/1\/1.webp"];</script>]]
    local pages = src:pages(T.stub({ [B .. "/manga/a/chapter-1"] = page }), { id = "a/chapter-1" })
    T.eq(#pages, 2); T.eq(pages[1].url, "https://img-r1.cdn.test/a/1/0.webp")
    T.eq(pages[1].fallback_urls[1], "https://img-r2.cdn.test/a/1/0.webp", "alt CDN")
    T.eq(pages[1].fallback_urls[2], "https://bk.cdn.test/a/1/0.webp", "backup CDN")
    T.eq(pages[2].headers.Referer, B .. "/", "image referer")
    T.check(not pcall(src.pages, src, T.stub({}), { id = "../x" }), "reject bad id")
    T.eq(#src:chapters(T.stub({ [B .. "/api/manga/a/chapters?limit=-1"] = '{"success":false}' }), { id = "a" }), 0,
        "API failure is an empty list")
end
