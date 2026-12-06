-- "Power off after sleep": the Kobo's own behaviour, reached through
-- KOReader's autosuspend plugin (its "autoshutdown" timer, which counts from
-- the last touch and also wakes the device to power it off while asleep).
-- KOReader's default is three days; KomaHon sets 45 minutes once, then the
-- user's choice (Settings > Reader) stays.
local Power = {}

Power.KEY = "autoshutdown_timeout_seconds"
Power.DEFAULT = 45 * 60

-- Once: KOReader's three days become 45 minutes. A value the user set
-- (anything else) is left alone.
function Power.setDefault(settings)
    if settings:isTrue("poweroff_default_set") then return end
    local cur = G_reader_settings:readSetting(Power.KEY)
    if cur == nil or cur == 3 * 24 * 60 * 60 then
        G_reader_settings:saveSetting(Power.KEY, Power.DEFAULT)
    end
    settings:saveSetting("poweroff_default_set", true)
end

function Power.get()
    return G_reader_settings:readSetting(Power.KEY) or 3 * 24 * 60 * 60
end

-- seconds, 0 = never. Takes effect now in the running autosuspend plugin.
function Power.set(seconds)
    G_reader_settings:saveSetting(Power.KEY, seconds)
    for _, name in ipairs({ "FileManager", "ReaderUI" }) do
        local ok, mod = pcall(require, name == "FileManager" and "apps/filemanager/filemanager"
            or "apps/reader/readerui")
        local ui = ok and mod and mod.instance
        local as = ui and ui.autosuspend
        if as then
            as.autoshutdown_timeout_seconds = seconds
            pcall(function() as:_unschedule(); as:_start() end)
        end
    end
end

return Power
