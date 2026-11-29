-- ManhuaHot (English). Madara theme; adapted from Keiyoushi (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
return Madara.new({
    id = "manhuahot", name = "ManhuaHot", lang = "en", version = 1, nsfw = false,
    mihon = { name = "ManhuaHot" },
    base_url = "https://manhuahot.com",
    icon_url = "https://manhuahot.com/wp-content/uploads/2024/04/cropped-favicon-mmh-180x180.png",
    description = "English manhua translations (Madara/WordPress).",
})
