-- Manhua Plus (English). Madara theme; adapted from Keiyoushi (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
return Madara.new({
    id = "manhuaplus", name = "Manhua Plus", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Manhua Plus" },
    base_url = "https://manhuaplus.com", page_selector_start = "read-container",
    icon_url = "https://manhuaplus.com/wp-content/uploads/2020/07/cropped-manhua-vuong-den-1-180x180.jpg",
    description = "English manhua (Chinese comics) translations, cultivation and martial arts (Madara/WordPress).",
})
