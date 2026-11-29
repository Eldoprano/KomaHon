-- Violet Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/violetscans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "violetscans", name = "Violet Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Violet Scans", id = "9079184529211162476" },
    base_url = "https://violetmanga.com", manga_dir = "/comics",
    icon_url = "https://violetmanga.com/wp-content/uploads/2024/11/2024-11-03-07-40-40-1730662840074-180x180.png",
    description = "English scanlation group focused on shoujo and josei manhwa (romance fantasy).",
})
