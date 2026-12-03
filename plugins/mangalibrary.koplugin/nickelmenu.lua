-- An optional "KOReader" entry in the Kobo home screen's NickelMenu, switched
-- on and off from Options. It lives in its own file in NickelMenu's config
-- folder, so KomaHon's own entry (manga-library) is never touched, and
-- turning it off just deletes the file. Nickel reads the config when it
-- starts, so a change shows after a Kobo restart.
local Nm = {}

Nm.DIR = os.getenv("MANGA_NM_DIR") or "/mnt/onboard/.adds/nm"
Nm.FILE = "koreader"
Nm.KOREADER = os.getenv("MANGA_NM_KOREADER") or "/mnt/onboard/.adds/koreader/koreader.sh"

function Nm.path() return Nm.DIR .. "/" .. Nm.FILE end

-- Only where NickelMenu is installed: its config folder exists.
function Nm.available()
    local lfs = require("libs/libkoreader-lfs")
    return lfs.attributes(Nm.DIR, "mode") == "directory"
end

function Nm.enabled()
    local f = io.open(Nm.path(), "r")
    if not f then return false end
    f:close()
    return true
end

function Nm.set(on)
    if not on then
        local ok, err = os.remove(Nm.path())
        if not ok and Nm.enabled() then return false, err end
        return true
    end
    local f, err = io.open(Nm.path(), "w")
    if not f then return false, err end
    f:write("# Added from KomaHon, Options. Delete this file to remove the entry.\n")
    f:write("menu_item:main:KOReader:cmd_spawn:quiet:exec /bin/sh " .. Nm.KOREADER .. "\n")
    f:close()
    return true
end

return Nm
