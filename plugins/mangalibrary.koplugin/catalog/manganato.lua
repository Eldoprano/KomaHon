-- Manganato (English), mirror www.manganato.gg (legacy MangaBox layout).
-- Shared code: sources/lib/mangabox.lua (Keiyoushi port). Its /search pages
-- sit behind a Cloudflare challenge, so text search uses the MangaGoku mirror
-- of the same network (identical slugs) and keeps manganato.gg links.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local MangaBox = dofile(HERE .. "../sources/lib/mangabox.lua")
return MangaBox.new({
    id = "manganato", name = "Manganato", base_url = "https://www.manganato.gg", legacy = true,
    mihon = { name = "Manganato", id = "1024627298672457456", chapter_base = "https://www.saiyanmanga.com" },
    search_fallback = "https://www.mangagoku.com",
    icon_url = "https://www.manganato.gg/images/favicon-manganato.webp",
    description = "Manganato (MangaNelo successor): large manga/manhwa catalogue of the Mangakakalot network.",
})
