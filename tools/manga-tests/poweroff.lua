-- Power off after sleep: 45 min default once, user's value kept.
local HERE = os.getenv("MANGA_REPO") .. "/plugins/mangalibrary.koplugin/"
local Power = dofile(HERE .. "poweroff.lua")
local LuaSettings = require("luasettings")
local fails = 0
local function check(name, ok) if not ok then fails = fails + 1 end print((ok and "ok   " or "FAIL ") .. name) end
local store = {}
G_reader_settings = { readSetting = function(_, k) return store[k] end, saveSetting = function(_, k, v) store[k] = v end }
local mem = { d = {}, isTrue = function(s, k) return s.d[k] == true end, saveSetting = function(s, k, v) s.d[k] = v end }
Power.setDefault(mem)
check("unset becomes 45 min", store[Power.KEY] == 2700)
store[Power.KEY] = 3 * 3600; mem.d = {}
Power.setDefault(mem)
check("user value kept", store[Power.KEY] == 3 * 3600)
store[Power.KEY] = 3 * 86400; Power.setDefault(mem)
check("runs once", store[Power.KEY] == 3 * 86400)
Power.set(3600)
check("set saves", Power.get() == 3600)
os.exit(fails == 0 and 0 or 1)
