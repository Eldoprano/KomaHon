-- King of Shojo (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/kingofshojo + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "kingofshojo", name = "King of Shojo", lang = "en", version = 1, nsfw = false,
    mihon = { name = "King of Shojo" },
    base_url = "https://kingofshojo.com", manga_dir = "/manga",
    icon_url = "https://i1.wp.com/kingofshojo.com/wp-content/uploads/2024/03/cropped-adawewtyy-180x180.png",
    description = "Large English library of shoujo and josei manhwa; some titles are tagged Mature.",
})
