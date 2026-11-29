-- Hand-written checks for the shared Madara base (sources/lib/madara.lua),
-- run against the MangaRead.org instance. No network.
return function(src, T)
    local repo_lib = debug.getinfo(1, "S").source:sub(2):match("(.*/)") .. "../../../../plugins/mangalibrary.koplugin/sources/lib/"
    local Madara = dofile(repo_lib .. "madara.lua")
    local C = T.C
    local now = C.utc(2026, 11, 28, 12)
    T.eq(Madara.date("Oct 29, 26"), C.utc(2026, 10, 29), "MMM d, yy")
    T.eq(Madara.date("16.01.2026", "dmy"), C.utc(2026, 1, 16), "dd.MM.yyyy")
    T.eq(Madara.date("<i>March 9, 2024</i>"), C.utc(2024, 3, 9), "markup stripped")
    T.eq(Madara.date("2 hours ago", nil, now), now - 7200, "relative")
    T.eq(Madara.date("Complete"), nil, "not a date")
    T.eq(Madara.img_from_attrs(' src="data:image/gif;base64,AA" data-src=" https://c.test/a.jpg "'), "https://c.test/a.jpg", "lazy src")
    T.eq(Madara.img_from_attrs(' srcset="https://c.test/s.jpg 175w, https://c.test/l.jpg 350w"'), "https://c.test/l.jpg", "largest srcset")

    local B = "https://www.mangaread.org"
    -- Archive cards, ids are site paths; foreign hosts are ignored.
    local list = [[<div class="page-item-detail manga"><div class="item-thumb"><a href="https://www.mangaread.org/manga/a-b/" title="A &amp; B">
        <img data-src="https://www.mangaread.org/wp-content/uploads/a-175x238.jpg" src="data:image/gif;base64,AA"></a></div>
        <div class="post-title font-title"><h3 class="h5"><a href="https://www.mangaread.org/manga/a-b/">A &amp; B</a></h3></div></div>
        <div class="page-item-detail manga"><div class="post-title"><h3><a href="https://evil.test/manga/x/">X</a></h3></div></div>
        <div class="page-item-detail manga"><div class="post-title"><h3><a href="/manga/c/">C</a></h3></div></div>
        <a class="nextpostslink" href="/manga/page/2/">next</a>]]
    local http = T.stub({ [B .. "/manga/page/2/?m_orderby=latest"] = list })
    local r = src:latest(http, 2)
    T.eq(#r.items, 2, "foreign host dropped")
    T.eq(r.items[1].id, "/manga/a-b/", "path id")
    T.eq(r.items[1].title, "A & B", "title")
    T.eq(r.items[1].cover_url, "https://www.mangaread.org/wp-content/uploads/a-175x238.jpg", "cover")
    T.eq(r.items[2].url, B .. "/manga/c/", "relative href")
    T.check(r.has_next, "has_next")
    http = T.stub({ [B .. "/?s=one+piece&post_type=wp-manga"] = list })
    T.eq(#src:search(http, "one piece", 1).items, 2, "search URL")

    -- Chapters: inline list empty -> manga ajax endpoint fails -> admin-ajax.
    local detail = [[<div class="post-title"><h1>Title <span class="manga-title-badges hot">HOT</span></h1></div>
        <div class="summary_image"><a href="#"><img data-src="https://www.mangaread.org/c.jpg"></a></div>
        <div class="post-content_item"><div class="summary-heading"><h5>Author(s)</h5></div><div class="summary-content"><div class="author-content"><a href="#">Au</a>, <a href="#">Updating</a></div></div></div>
        <div class="post-content_item"><div class="summary-heading"><h5>Genre(s)</h5></div><div class="summary-content"><div class="genres-content"><a href="#">Action</a>, <a href="#">Drama</a></div></div></div>
        <div class="post-content_item"><div class="summary-heading"><h5>Status</h5></div><div class="summary-content">Completed</div></div>
        <div class="description-summary"><div class="summary__content show-more"><p>Line one.</p><p>Line two.</p></div></div>
        <div id="manga-chapters-holder" data-id="42"></div>]]
    local ajax_list = [[<ul><li class="wp-manga-chapter"><a href="https://www.mangaread.org/manga/t/chapter-2/">Chapter 2 - Name</a>
        <span class="chapter-release-date"><a href="#" title="3 days ago" class="c-new-tag">new</a></span></li>
        <li class="wp-manga-chapter"><a href="https://www.mangaread.org/manga/t/chapter-1/">Chapter 1</a>
        <span class="chapter-release-date"><i>02.01.2024</i></span></li>
        <li class="wp-manga-chapter"><a href="https://www.mangaread.org/manga/t/chapter-1/">Duplicate</a></li></ul>]]
    http = T.stub({
        [B .. "/manga/t/"] = detail,
        ["POST " .. B .. "/manga/t/ajax/chapters/ "] = function() error("HTTP 404 from www.mangaread.org", 0) end,
        ["POST " .. B .. "/wp-admin/admin-ajax.php action=manga_get_chapters&manga=42"] = ajax_list,
    })
    local manga = { id = "/manga/t/" }
    local d = src:details(http, manga)
    T.eq(d.title, "Title", "badge removed from title")
    T.eq(d.author, "Au", "Updating placeholder dropped")
    T.eq(table.concat(d.genres, ","), "Action,Drama", "genres")
    T.eq(d.status, "completed", "status")
    T.eq(d.description, "Line one.\nLine two.", "description")
    T.eq(d.cover_url, B .. "/c.jpg", "cover")
    local ch = src:chapters(http, manga)
    T.eq(#ch, 2, "admin-ajax fallback and dedupe")
    T.eq(ch[1].title, "Chapter 2 - Name", "title")
    T.eq(ch[1].number, 2, "number")
    T.check(ch[1].date_upload and ch[1].date_upload > os.time() - 4 * 86400 and ch[1].date_upload < os.time(), "relative date from title")
    T.eq(ch[2].date_upload, C.utc(2024, 1, 2), "dmy date")
    T.eq(#http.calls, 3, "details page fetched once for details+chapters")

    -- Pages: page-break images, single-pager redirect, protector error.
    http = T.stub({
        [B .. "/manga/t/chapter-1/"] = [[<div id="single-pager"></div>]],
        [B .. "/manga/t/chapter-1/?style=list"] = [[<img src="/logo.png"><div class="reading-content">
            <div class="page-break no-gaps"><img id="image-0" src="
               https://www.mangaread.org/data/0.jpg" class="wp-manga-chapter-img"></div>
            <div class="page-break"><img data-src="https://www.mangaread.org/data/1.jpg" src="data:image/gif;base64,AA"></div>
            </div><div class="c-select-bottom"><img src="/ad.png"></div>]],
        [B .. "/manga/t/chapter-2/"] = [[<script id="chapter-protector-data">var x;</script>]],
    })
    local pages = src:pages(http, { id = "/manga/t/chapter-1/" })
    T.eq(#pages, 2, "page-break images only")
    T.eq(pages[1].url, B .. "/data/0.jpg", "whitespace trimmed")
    T.eq(pages[2].url, B .. "/data/1.jpg", "lazy page")
    T.eq(pages[1].headers.Referer, B .. "/manga/t/chapter-1/", "chapter referer")
    local ok, err = pcall(src.pages, src, http, { id = "/manga/t/chapter-2/" })
    T.check(not ok and err:find("protector", 1, true), "protector reported")
    T.check(not pcall(src.chapters, src, http, { id = "/manga/../etc/" }), "path traversal rejected")
end
