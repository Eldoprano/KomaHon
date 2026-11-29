-- MangaDex (Deutsch). Official public API; shared code in sources/lib/mangadex_base.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "../sources/lib/mangadex_base.lua")
return Base.new({ id = "mangadex_de", name = "MangaDex (Deutsch)", lang = "de", dex_lang = "de" })
