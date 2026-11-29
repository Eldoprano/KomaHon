-- Hand-written MangaThemesia base checks (sources/lib/mangathemesia.lua) run
-- against the Thunder Scans instance: filters, the three info layouts, locked
-- chapters, reader fallbacks and Referer headers.
return function(src, T)
    local B = "https://en-thunderscans.com"
    local url
    local http = T.stub({})
    function http:get(u, headers)
        url = u
        T.check(headers and headers.Referer == B .. "/", "Referer on every page request")
        return self.body
    end
    http.body = [[<div class="listupd"><div class="bs"><div class="bsx"><a href="https://en-thunderscans.com/comics/a-b/" title="Attr title">
        <img data-src="/wp-content/c.jpg"><div class="tt"> Text &amp; Title </div></a></div></div>
        <div class="bs"><div class="bsx"><a href="https://en-thunderscans.com/comics/novel-x/" title="N"><span class="novelabel">Novel</span></a></div></div>
        <div class="bs"><div class="bsx"><a href="https://other.example/comics/x/" title="X"></a></div></div></div>
        <div class="hpage"><a href="?page=2" class="r">Next</a></div>]]
    local r = src:search(http, "a b", 2, { status = "completed", type = "Manhwa", sort = "bogus" })
    T.eq(url, B .. "/comics/?page=2&title=a+b&status=completed&type=Manhwa", "search URL and filter sanitising")
    T.eq(#r.items, 1, "novels and foreign links skipped")
    T.eq(r.items[1].id, "a-b"); T.eq(r.items[1].title, "Text & Title")
    T.eq(r.items[1].cover_url, B .. "/wp-content/c.jpg"); T.eq(r.items[1].cover_headers.Referer, B .. "/")
    T.check(r.has_next, "hpage next")
    src:popular(http, 1)
    T.eq(url, B .. "/comics/?page=1&order=popular")
    src:latest(http, 3)
    T.eq(url, B .. "/comics/?page=3&order=update")

    -- infotable layout, locked chapters, missing dates fall back to dateModified
    http.body = [[<article itemtype="http://schema.org/CreativeWorkSeries"><h1 class="entry-title">Series</h1>
        <div class="entry-content" itemprop="description"><p>Line one<br>Line two</p></div>
        <div class="thumb"><img data-lazy-src="https://cdn.test/c.webp" src="data:x"></div>
        <table class="infotable"><tr><td>Status</td><td>Completed</td></tr><tr><td>Type</td><td>Manhua</td></tr>
        <tr><td>Author</td><td>n/a</td></tr><tr><td>Artist </td></td><td>Art Ist</td></tr></table>
        <time itemprop="dateModified" datetime="2024-01-02T00:00:00+00:00">x</time>
        <div class="seriestugenre"><a href="#">slice of life</a> <a href="#">Action</a></div></article>
        <div id="chapterlist"><ul>
        <li data-num="3"><a data-bs-target="#lockedChapterModal" data-coin="50"><span class="chapternum">Chapter 3</span></a></li>
        <li data-num="2.5"><a href="https://en-thunderscans.com/series-chapter-2-5/"><span class="chapternum">Chapter 2.5 - Name</span></a></li>
        <li data-num="1"><a href="https://en-thunderscans.com/series-chapter-1/"><span class="chapternum">Chapter 1</span><span class="chapterdate">March 5, 2023</span></a></li>
        </ul></div>]]
    local d = src:details(http, { id = "series" })
    T.eq(url, B .. "/comics/series/", "series URL from id")
    T.eq(d.title, "Series"); T.eq(d.status, "completed"); T.eq(d.author, nil, "n/a placeholder dropped")
    T.eq(d.artist, "Art Ist", "stray </td> tolerated"); T.eq(d.description, "Line one\nLine two")
    T.eq(table.concat(d.genres, ","), "Slice Of Life,Action,Manhua"); T.eq(d.cover_url, "https://cdn.test/c.webp")
    local ch = src:chapters(http, { id = "series" })
    T.eq(#ch, 2, "locked chapter skipped")
    T.eq(ch[1].id, "series-chapter-2-5"); T.eq(ch[1].title, "Chapter 2.5 - Name"); T.eq(ch[1].number, 2.5)
    T.eq(ch[1].date_upload, T.C.utc(2024, 1, 2), "dateModified fallback")
    T.eq(ch[2].date_upload, T.C.utc(2023, 3, 5)); T.eq(ch[2].scanlator, nil)

    -- imptdt layout
    http.body = [[<div class="main-info"><h1 class="entry-title">S2</h1><div class="tsinfo">
        <div class="imptdt"><div class="status"><span></span> <i>Ignored</i></div></div>
        <div class="imptdt"><h1> Status </h1> <i>On Hiatus</i></div>
        <div class="imptdt">Type <a href="?type=Manga">Manga</a></div>
        <div class="imptdt">Author <i>Au Thor</i></div><div class="imptdt">Posted By <i>admin</i></div></div>
        <div class="wd-full"><span class="mgen"><a>Drama</a></span></div></div><div id="chapterlist"></div>]]
    d = src:details(http, { id = "s2", url = B .. "/comics/s2/" })
    T.eq(d.status, "hiatus"); T.eq(d.author, "Au Thor"); T.eq(table.concat(d.genres, ","), "Drama,Manga")

    -- pages: ts_reader JSON, base64 ts_reader, #readerarea fallback, failure
    http.body = [[<div id="readerarea"></div><script>ts_reader.run({"sources":[{"source":"S1","images":["https:\/\/cdn.test\/1.webp","\/wp-content\/2.jpg"]}],"x":{"y":1}});</script>]]
    local p = src:pages(http, { id = "series-chapter-1", url = B .. "/series-chapter-1/" })
    T.eq(#p, 2); T.eq(p[1].url, "https://cdn.test/1.webp"); T.eq(p[2].url, B .. "/wp-content/2.jpg")
    T.eq(p[1].headers.Referer, B .. "/")
    local mime = require("mime")
    http.body = '<script src="data:text/javascript;base64,' .. mime.b64('ts_reader.run({"sources":[{"images":["https://cdn.test/b.png"]}]});') .. '"></script>'
    T.eq(src:pages(http, { id = "series-chapter-1" })[1].url, "https://cdn.test/b.png", "base64 reader script")
    T.eq(url, B .. "/series-chapter-1/", "chapter URL from id")
    http.body = [[<div id="readerarea"><p><img src="data:image/gif;base64,AA" data-src="https://cdn.test/3.jpg"><img src="https://cdn.test/4.jpg"></p></div>]]
    p = src:pages(http, { url = B .. "/c/" })
    T.eq(#p, 2); T.eq(p[1].url, "https://cdn.test/3.jpg")
    http.body = "<div id='readerarea'></div>"
    T.check(not pcall(src.pages, src, http, { url = B .. "/c/" }), "no images is an error")
    http.body = "<title>Just a moment...</title>"
    T.check(not pcall(src.popular, src, http, 1), "browser challenge detected")
end
