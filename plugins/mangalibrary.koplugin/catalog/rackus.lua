-- Rackus (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/rackus + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "rackus", name = "Rackus", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Rackus", version_id = 3 },
    base_url = "https://rackusreads.com", manga_dir = "/manga",
    icon_url = "https://rackusreads.com/wp-content/uploads/2024/09/cropped-RACKLOGO2-180x180.png",
    description = "Small English scanlation group (sports, drama and BL manhwa).",
})
