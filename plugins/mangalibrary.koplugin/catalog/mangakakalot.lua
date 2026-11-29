-- Mangakakalot (English), current default mirror www.mangagoku.com (modern
-- MangaBox layout). Shared code: sources/lib/mangabox.lua (Keiyoushi port).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local MangaBox = dofile(HERE .. "../sources/lib/mangabox.lua")
return MangaBox.new({
    id = "mangakakalot", name = "Mangakakalot", base_url = "https://www.mangagoku.com", legacy = false,
    mihon = { name = "Mangakakalot", chapter_base = "https://www.katamanga.com", title_slug = true },
    icon_url = "https://www.mangagoku.com/images/goku/apple-touch-icon.png",
    description = "Mangakakalot network (mirror MangaGoku): huge manga, manhwa and manhua catalogue, updated daily.",
})
