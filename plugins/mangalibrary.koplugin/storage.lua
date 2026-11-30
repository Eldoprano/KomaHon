-- Where downloads can go and how much room is left: the device's own storage
-- and, when one is in, an SD card. Each downloaded chapter keeps its full
-- path, so changing the place only affects new downloads.
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

-- One shared copy, so every screen (and a test) sees the same functions.
if package.loaded["mangalibrary/storage"] then return package.loaded["mangalibrary/storage"] end
local Storage = {}
package.loaded["mangalibrary/storage"] = Storage

-- Mount points from /proc/mounts (an SD card's folder exists even when no
-- card is in, so the folder alone says nothing).
function Storage.mounts()
    local out = {}
    local f = io.open("/proc/mounts", "r")
    if not f then return out end
    for line in f:lines() do
        local mp = line:match("^%S+%s+(%S+)")
        if mp then out[(mp:gsub("\\040", " "))] = true end
    end
    f:close()
    return out
end

-- The places this kind of device offers: { id, label, root, folder, card }.
-- card = only there while mounted.
function Storage.candidates()
    local Device = require("device")
    if Device:isKobo() then
        return { { id = "device", label = "Device", root = "/mnt/onboard", folder = "/mnt/onboard/Manga" },
                 { id = "sd", label = "SD card", root = "/mnt/sd", folder = "/mnt/sd/Manga", card = true } }
    elseif Device:isPocketBook() then
        return { { id = "device", label = "Device", root = "/mnt/ext1", folder = "/mnt/ext1/Manga" },
                 { id = "sd", label = "SD card", root = "/mnt/ext2", folder = "/mnt/ext2/Manga", card = true } }
    elseif Device:isKindle() then
        return { { id = "device", label = "Device", root = "/mnt/us", folder = "/mnt/us/manga" } }
    end
    return {}
end

-- { total = bytes, free = bytes } for the volume holding path, or nil.
function Storage.space(path)
    if type(path) ~= "string" then return nil end
    -- The folder may not exist yet: ask about the nearest existing parent.
    while path ~= "" and lfs.attributes(path, "mode") ~= "directory" do
        path = path:match("^(.*)/[^/]*$") or ""
    end
    if path == "" then path = "/" end
    local d = util.diskUsage(path)
    if not d or not d.total or d.total <= 0 then return nil end
    return { total = d.total, free = d.available or 0 }
end

-- The places available right now, each with its free space.
function Storage.volumes()
    local mounts, out = nil, {}
    for _, c in ipairs(Storage.candidates()) do
        local present = lfs.attributes(c.root, "mode") == "directory"
        if present and c.card then
            mounts = mounts or Storage.mounts()
            present = mounts[c.root] == true
        end
        local space = present and Storage.space(c.root)
        if space then
            out[#out + 1] = { id = c.id, label = c.label, root = c.root, folder = c.folder,
                total = space.total, free = space.free }
        end
    end
    return out
end

-- The volume a folder is on, from a volumes() list.
function Storage.volumeOf(volumes, folder)
    folder = (folder or ""):gsub("/+$", "")
    local best
    for _, v in ipairs(volumes) do
        if folder == v.root or folder:sub(1, #v.root + 1) == v.root .. "/" then
            if not best or #v.root > #best.root then best = v end
        end
    end
    return best
end

function Storage.size(bytes)
    if not bytes then return "?" end
    if bytes >= 1024 ^ 3 then return string.format("%.1f GB", bytes / 1024 ^ 3) end
    if bytes >= 1024 ^ 2 then return string.format("%d MB", math.floor(bytes / 1024 ^ 2)) end
    return string.format("%d KB", math.floor(bytes / 1024))
end

function Storage.freeText(space)
    if not space then return "Free space unknown" end
    return Storage.size(space.free) .. " free of " .. Storage.size(space.total)
end

return Storage
