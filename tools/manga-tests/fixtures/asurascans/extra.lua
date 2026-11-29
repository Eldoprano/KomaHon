-- Asura Scans: premium filtering, locked and tile-scrambled chapters.
return function(src, T)
    local http = T.stub({
        ["https://api.asurascans.com/api/series/demo/chapters"] = [[{"data":[
            {"number":3,"title":"Paid","is_premium":true,"published_at":"2026-01-03T00:00:00Z"},
            {"number":2.5,"title":"Side &amp; Story","is_premium":false,"published_at":"2026-01-02T00:00:00Z"},
            {"number":1,"title":"Chapter 1","is_premium":false,"created_at":"2026-01-01T00:00:00Z"}]}]],
        ["https://api.asurascans.com/api/series/demo/chapters/2.5"] = [[{"data":{"access_gate":"","is_locked":false,
            "chapter":{"pages":[{"url":"https://cdn.test/a.webp","tiles":[3,1,0,2]}]}}}]],
        ["https://api.asurascans.com/api/series/demo/chapters/1"] = [[{"data":{"access_gate":"premium","is_locked":true,"chapter":{"pages":[]}}}]],
    })
    local ch = src:chapters(http, { id = "demo" })
    T.eq(#ch, 2, "premium chapter hidden")
    T.eq(ch[1].id, "demo/2.5"); T.eq(ch[1].title, "Chapter 2.5: Side & Story"); T.eq(ch[1].number, 2.5)
    T.eq(ch[2].title, "Chapter 1", "redundant title not repeated")
    T.eq(ch[2].date_upload, T.C.utc(2026, 1, 1))
    local ok, err = pcall(src.pages, src, http, ch[1])
    T.check(not ok and err:find("scrambled", 1, true), "tiles rejected")
    ok, err = pcall(src.pages, src, http, ch[2])
    T.check(not ok and err:find("locked", 1, true), "locked rejected")
    T.check(not pcall(src.details, src, http, { id = "../x" }), "bad id")
end
