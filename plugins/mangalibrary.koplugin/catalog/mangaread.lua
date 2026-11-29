-- MangaRead.org (English). Madara theme; adapted from Keiyoushi (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
return Madara.new({
    id = "mangaread", name = "MangaRead.org", lang = "en", version = 1, nsfw = false,
    mihon = { name = "MangaRead.org" },
    base_url = "https://www.mangaread.org", date_order = "dmy",
    icon_url = "https://www.mangaread.org/wp-content/uploads/2017/10/cropped-unnamed-32x32.png",
    description = "Large English manga, manhwa and manhua reader (Madara/WordPress).",
})
