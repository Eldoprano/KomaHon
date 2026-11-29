-- MangaDex (Español). Official public API; shared code in sources/lib/mangadex_base.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "../sources/lib/mangadex_base.lua")
return Base.new({ id = "mangadex_es", name = "MangaDex (Español)", lang = "es", dex_lang = "es" })
