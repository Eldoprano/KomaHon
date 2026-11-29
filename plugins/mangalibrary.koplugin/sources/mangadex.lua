-- MangaDex (English). Official public API: https://api.mangadex.org/docs/
-- Shared implementation in lib/mangadex_base.lua; other languages live in
-- catalog/mangadex_<lang>.lua. The id "mangadex" is persisted in libraries.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Base = dofile(HERE .. "lib/mangadex_base.lua")
return Base.new({ id = "mangadex", name = "MangaDex (English)", lang = "en", dex_lang = "en" })
