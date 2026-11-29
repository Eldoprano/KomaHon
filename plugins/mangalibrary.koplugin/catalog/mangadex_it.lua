-- MangaDex (Italiano). Official public API; shared code in sources/lib/mangadex_base.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "../sources/lib/mangadex_base.lua")
return Base.new({ id = "mangadex_it", name = "MangaDex (Italiano)", lang = "it", dex_lang = "it" })
