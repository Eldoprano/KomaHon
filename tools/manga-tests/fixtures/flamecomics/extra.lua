-- Flame Comics: a stale Next.js build id (HTTP 404) is refreshed once.
return function(src, T)
    local builds = { "OLD", "NEW" }
    local n = 0
    local http = T.stub({
        ["https://flamecomics.xyz/404"] = function()
            n = n + 1
            return '<script id="__NEXT_DATA__" type="application/json">{"buildId":"' .. builds[n] .. '"}</script>'
        end,
        ["https://flamecomics.xyz/_next/data/OLD/latest.json"] = function() error("HTTP 404 from flamecomics.xyz", 0) end,
        ["https://flamecomics.xyz/_next/data/NEW/latest.json"] = [[{"pageProps":{"allSeries":[
            {"series_id":7,"title":"A &amp; B","cover":"thumb.webp","last_edit":5},{"title":"no id"}]}}]],
    })
    src._forget_build() -- drop the id cached by the replay test
    local r = src:latest(http, 1)
    T.eq(#r.items, 1); T.eq(r.items[1].title, "A & B"); T.eq(r.items[1].id, "7")
    T.eq(r.items[1].cover_url, "https://cdn.flamecomics.xyz/uploads/images/series/7/thumb.webp?5")
end
