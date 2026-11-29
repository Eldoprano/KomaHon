-- Thunder Scans (English, MangaThemesia theme). Shared code: sources/lib/mangathemesia.lua,
-- adapted from Keiyoushi's src/en/thunderscans + lib-multisrc/mangathemesia (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Theme = dofile(HERE .. "../sources/lib/mangathemesia.lua")
return Theme.new({
    id = "thunderscans", name = "Thunder Scans", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Thunder Scans" },
    base_url = "https://en-thunderscans.com", manga_dir = "/comics",
    icon_url = "https://en-thunderscans.com/wp-content/uploads/2023/12/cropped-EN-TH-WEB-180x180.png",
    description = "English scanlation group translating manhua and manhwa (action, martial arts, fantasy). Paid early-access chapters are hidden.",
})
