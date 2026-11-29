-- Arena Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/arenascans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "arenascans", name = "Arena Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Arena Scans" },
    base_url = "https://arenascan.com", manga_dir = "/manga",
    icon_url = "https://arenascan.com/wp-content/uploads/2024/05/37353d5b-214e-4d1d-acef-265067ef0c8e_c03f4d14-ddbc-48ff-b7cb-b19366af81b4.png",
    description = "English romance and drama manhwa; some titles are tagged for mature readers.",
})
