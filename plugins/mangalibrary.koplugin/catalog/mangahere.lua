-- MangaHere (English). Shared MangaHere/MangaFox engine in sources/lib/foxbase.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "../sources/lib/foxbase.lua")
return Base.new({
    id = "mangahere", name = "MangaHere", version = 1,
    mihon = { name = "Mangahere", id = "2" },
    base = "https://www.mangahere.cc", mobile = "https://m.mangahere.cc",
    first_page = "/directory/1.htm", page_path = "/directory/%d.htm",
    icon_url = "https://www.mangahere.cc/favicon.ico",
    description = "Long-running manga aggregator. Many famous licensed series are listed but their "
        .. "chapters were removed; lesser-known titles read fine.",
})
