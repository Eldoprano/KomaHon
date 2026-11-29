-- MangaOwl.io (English, unofficial copy of the old MangaOwl). Madara theme;
-- adapted from Keiyoushi (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
return Madara.new({
    id = "mangaowl", name = "MangaOwl.io (unoriginal)", lang = "en", version = 1, nsfw = false,
    mihon = { name = "MangaOwl.io (unoriginal)" },
    base_url = "https://mangaowl.io", manga_path = "read-1",
    icon_url = "https://mangaowl.io/wp-content/uploads/2017/10/logo.png",
    description = "English manga and manhwa reader (Madara/WordPress); not the original MangaOwl.",
})
