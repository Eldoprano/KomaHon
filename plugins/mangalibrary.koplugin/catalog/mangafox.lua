-- MangaFox / FanFox (English). Shared MangaHere/MangaFox engine in sources/lib/foxbase.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "../sources/lib/foxbase.lua")
return Base.new({
    id = "mangafox", name = "MangaFox (FanFox)", version = 1,
    mihon = { name = "MangaFox" },
    base = "https://fanfox.net", mobile = "https://m.fanfox.net",
    first_page = "/directory/", page_path = "/directory/%d.html",
    icon_url = "https://fanfox.net/favicon.ico",
    description = "Classic manga aggregator (sister site of MangaHere). Licensed series are listed "
        .. "but their chapters were removed.",
})
