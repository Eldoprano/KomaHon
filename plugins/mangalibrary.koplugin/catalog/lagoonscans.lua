-- Lagoon Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/lagoonscans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "lagoonscans", name = "Lagoon Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Lagoon Scans" },
    base_url = "https://lagoonscans.com", manga_dir = "/manga",
    icon_url = "https://i1.wp.com/lagoonscans.com/wp-content/uploads/2025/10/cropped-3423423434-180x180.webp",
    description = "English scanlations of action and fantasy manhwa.",
})
