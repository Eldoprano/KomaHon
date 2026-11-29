-- Manhwatop (English). Madara theme; adapted from Keiyoushi (Apache-2.0).
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
return Madara.new({
    id = "manhwatop", name = "Manhwatop", lang = "en", version = 1, nsfw = false,
    mihon = { name = "Manhwatop" },
    base_url = "https://manhwatop.com",
    description = "English manhwa and manhua reader (Madara/WordPress). Some titles are mature.",
})
