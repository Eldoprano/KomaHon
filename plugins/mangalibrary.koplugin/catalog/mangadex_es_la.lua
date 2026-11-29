-- MangaDex (Español, Latinoamérica). Official public API; shared code in sources/lib/mangadex_base.lua.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "../sources/lib/mangadex_base.lua")
return Base.new({ id = "mangadex_es_la", name = "MangaDex (Español, Latinoamérica)", lang = "es-419", dex_lang = "es-la" })
