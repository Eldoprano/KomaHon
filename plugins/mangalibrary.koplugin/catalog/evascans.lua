-- Eva Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/evascans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "evascans", name = "Eva Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Eva Scans" },
    base_url = "https://evascans.net", manga_dir = "/series",
    icon_url = "https://i1.wp.com/evascans.net/wp-content/uploads/2026/09/2026-09-14-11-20-35-1789428035312-180x180.png",
    description = "English scanlations of romance and fantasy manhwa. Coin-locked chapters are hidden.",
})
