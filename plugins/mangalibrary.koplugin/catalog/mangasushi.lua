-- Mangasushi (English). Madara theme; adapted from Keiyoushi (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
return Madara.new({
    id = "mangasushi", name = "Mangasushi", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Mangasushi" },
    base_url = "https://mangasushi.org",
    icon_url = "https://mangasushi.org/wp-content/uploads/2022/01/cropped-MS_LOGO-180x180.png",
    description = "English manga scans, mostly light-novel adaptations and isekai (Madara/WordPress).",
})
