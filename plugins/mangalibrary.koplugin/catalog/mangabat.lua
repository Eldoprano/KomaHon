-- Mangabat (English), mirror www.mangabats.com (legacy MangaBox layout).
-- Shared code: sources/lib/mangabox.lua (Keiyoushi port). Text search falls
-- back to the MangaGoku mirror of the same network (see manganato.lua).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local MangaBox = dofile(HERE .. "../sources/lib/mangabox.lua")
return MangaBox.new({
    id = "mangabat", name = "Mangabat", base_url = "https://www.mangabats.com", legacy = true,
    mihon = { name = "Mangabat", chapter_base = "https://www.mangabats.com" },
    search_fallback = "https://www.mangagoku.com",
    icon_url = "https://www.mangabats.com/images/favicon-bat.webp",
    description = "Mangabat: Mangakakalot-network mirror with the classic layout.",
})
