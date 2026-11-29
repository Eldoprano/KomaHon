-- WEBTOON: latest() depends on the weekday, so it is tested with a stub here.
return function(src, T)
    local seen
    local http = T.stub({})
    function http:get(url, headers)
        seen = url
        T.check(headers and headers.Cookie and headers.Cookie:find("ageGatePass=true", 1, true), "age gate cookie")
        T.check(headers["User-Agent"]:find("Windows", 1, true), "desktop UA (mobile UA redirects to m.)")
        return [[<div class="webtoon_list_wrap"><ul class="webtoon_list"><li>
            <a href="https://www.webtoons.com/en/canvas/my-canvas/list?title_no=12345" class="link">
            <img src="https://webtoon-phinf.pstatic.net/a.jpg?type=q90"><strong class="title">My &amp; Canvas</strong></a></li>
            <li><a href="https://www.webtoons.com/en/notice"><strong class="title">Not a series</strong></a></li></ul></div>]]
    end
    local r = src:latest(http, 1)
    T.check(seen:match("^https://www%.webtoons%.com/en/originals/%a+day%?sortOrder=UPDATE$"), "latest url " .. seen)
    T.eq(#r.items, 1, "non-series links skipped")
    T.eq(r.items[1].id, "/en/canvas/my-canvas/list?title_no=12345")
    T.eq(r.items[1].title, "My & Canvas")
    T.eq(r.items[1].cover_headers.Referer, "https://www.webtoons.com/")
    T.eq(#src:popular(http, 5).items, 0, "only four ranking pages")
    -- Canvas titles use the canvas episode API with a language code.
    function http:get(url)
        seen = url
        return [[{"result":{"episodeList":[{"episodeNo":1,"episodeTitle":"Ep. 1 &amp; intro",
            "viewerLink":"/en/canvas/my-canvas/ep-1/viewer?title_no=12345&episode_no=1","exposureDateMillis":1704153600000}],"nextCursor":null}}]]
    end
    local ch = src:chapters(http, r.items[1])
    T.eq(seen, "https://m.webtoons.com/api/v1/canvas/12345/episodes?pageSize=99999&readingLanguageCode=en")
    T.eq(ch[1].title, "Ep. 1 & intro"); T.eq(ch[1].date_upload, 1704153600); T.eq(ch[1].number, 1)
    T.check(not pcall(src.chapters, src, http, { id = "../etc/passwd" }), "reject bad ids")
end
