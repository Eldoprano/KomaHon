-- Downloads and storage page (Settings → Downloads and storage), with a
-- device and an SD card as a Kobo shows them.
local UIManager = require("ui/uimanager")
local app = PLUGIN.app
app.covers.start = function() end
app.queue._schedule = function() end
local Storage = dofile(SHOT_DIR .. "/../../../plugins/mangalibrary.koplugin/storage.lua")
local GB = 1024 ^ 3
Storage.candidates = function()
    return { { id = "device", label = "Device", root = "/mnt/onboard", folder = "/mnt/onboard/Manga" },
             { id = "sd", label = "SD card", root = "/mnt/sd", folder = "/mnt/sd/Manga", card = true } }
end
Storage.volumes = function()
    return { { id = "device", label = "Device", root = "/mnt/onboard", folder = "/mnt/onboard/Manga", total = 1.8 * GB, free = 0.4 * GB },
             { id = "sd", label = "SD card", root = "/mnt/sd", folder = "/mnt/sd/Manga", total = 29.7 * GB, free = 21.3 * GB } }
end
Storage.space = function() return { total = 1.8 * GB, free = 0.4 * GB } end
app.settings:saveSetting("download_dir", "/mnt/onboard/Manga")
app:showTab("more")
app:open("options", { kind = "settings" })
UIManager:forceRePaint()
shot("storage_settings_row")
app:open("options", { kind = "storage" })
UIManager:forceRePaint()
shot("storage_page")
