-- Aster Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/asterscans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "asterscans", name = "Aster Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Aster Scans" },
    base_url = "https://asterscans.com", manga_dir = "/manga",
    icon_url = "https://i3.wp.com/asterscans.com/wp-content/uploads/2026/08/cropped-astro-icon-180x180.png",
    description = "Small English scanlation group translating romance manhwa.",
})
