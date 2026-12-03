local root = assert(arg[1])
local dir = "/tmp/manga-nm-test"
os.execute("rm -rf " .. dir .. " && mkdir -p " .. dir)
local lfs = require("libs/libkoreader-lfs")
local Nm = dofile(root .. "/plugins/mangalibrary.koplugin/nickelmenu.lua")

Nm.DIR = dir .. "/missing"
assert(not Nm.available(), "no NickelMenu folder, no row")

Nm.DIR = dir
assert(Nm.available() and not Nm.enabled())
assert(Nm.set(true) and Nm.enabled())
local f = assert(io.open(Nm.path())); local text = f:read("*a"); f:close()
assert(text:find("menu_item:main:KOReader:cmd_spawn:quiet:exec /bin/sh /mnt/onboard/.adds/koreader/koreader.sh", 1, true), text)
assert(Nm.set(true) and Nm.enabled(), "switching on twice is fine")
assert(Nm.set(false) and not Nm.enabled())
assert(lfs.attributes(Nm.path()) == nil)
assert(Nm.set(false), "switching off twice is fine")
print("nickelmenu: all checks passed")
