-- Madara Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/madarascans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "madarascans", name = "Madara Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Madara Scans" },
    base_url = "https://madarascans.net", manga_dir = "/series",
    icon_url = "https://i0.wp.com/madarascans.net/wp-content/uploads/2026/09/2026-09-14-11-21-31-1789428091254-180x180.webp",
    description = "English scanlations of action and fantasy manhwa. Paid chapters are hidden.",
})
