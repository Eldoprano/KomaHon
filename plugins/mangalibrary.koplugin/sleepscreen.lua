-- KomaHon's sleep and power-off screen (setting "Sleep screen"):
--   page  the page on screen stays, with the sleep message (KOReader's
--         "Leave screen as-is")
--   logo  the KomaHon logo
--   name  the "komahon" lettering
--   text  a white screen with the sleep message
-- An NSFW manga (open in the reader, or its manga page on screen) never
-- stays on screen: "page" turns into the logo.
--
-- Applies only while KomaHon is in use (a KomaHon screen is up, or a chapter
-- opened from it is in the reader); reading ordinary books keeps KOReader's
-- own sleep screen. Nothing is written to KOReader's settings: KomaHon wraps
-- Screensaver:setup and changes the mode it picked for this one sleep, so
-- KOReader's sleep screen settings stay as the user set them. The sleep
-- message text and position still come from KOReader's settings.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Reading = dofile(HERE .. "reading.lua")

local Sleep = {}
Sleep.CHOICES = { "page", "page_always", "logo", "name", "text" }
Sleep.LOGO = HERE .. "assets/sleep_logo.png"
Sleep.NAME = HERE .. "assets/sleep_name.png"

-- Genres sources use for adult content (lower case).
local ADULT_GENRES = { hentai = true, adult = true, smut = true, erotica = true, pornographic = true,
    ecchi = true, mature = true, ["18+"] = true, ["r-18"] = true, ["r18"] = true, nsfw = true }

-- An entry counts as NSFW when its source is flagged 18+ (extension, catalog
-- or Suwayomi `isNsfw`), the source marked the manga itself (MangaDex
-- erotica/pornographic content rating), or one of its genres is an adult one.
function Sleep.isNsfw(app, entry)
    if type(entry) ~= "table" then return false end
    local source = app.sources and app.sources[entry.source]
    if source and source.nsfw == true then return true end
    local manga = entry.manga or {}
    if manga.nsfw == true then return true end
    for _, genre in ipairs(type(manga.genres) == "table" and manga.genres or {}) do
        if ADULT_GENRES[tostring(genre):lower():match("^%s*(.-)%s*$")] then return true end
    end
    return false
end

-- The manga in use, and whether KomaHon is in use at all.
function Sleep.current(app)
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    if reader and reader.document then
        local _, entry = Reading.current(app, reader)
        return entry ~= nil, entry
    end
    local top = app.top and app:top()
    if not top or top.closed then return false end
    return true, top.entry
end

-- The effective mode for this sleep, or nil to leave KOReader alone.
function Sleep.mode(app)
    local active, entry = Sleep.current(app)
    if not active then return nil end
    local mode = app:pref("sleep_screen") or "page"
    if mode == "page" and Sleep.isNsfw(app, entry) then mode = "logo" end
    if mode == "page_always" then mode = "page" end -- the page stays, 18+ or not
    return mode
end

-- Change what Screensaver:setup chose (ss is the Screensaver module).
function Sleep.apply(app, ss)
    if not ss.ui then return end
    local mode = Sleep.mode(app)
    if not mode then return end
    ss.image = nil
    ss.overlay_message = nil -- the message below says "Powered off" already
    ss.show_message = true
    if mode == "logo" or mode == "name" then
        ss.screensaver_type = "random_image" -- an image file, shown as is
        ss.image_file = mode == "logo" and Sleep.LOGO or Sleep.NAME
        ss.screensaver_background = "white"
    elseif mode == "text" then
        ss.screensaver_type = "message"
        ss.image_file = nil
        ss.screensaver_background = "white"
    else
        ss.screensaver_type = "disable"
        ss.image_file = nil
        ss.screensaver_background = "none"
    end
    return mode
end

-- Once per KOReader process.
function Sleep.install(app)
    local Screensaver = require("ui/screensaver")
    if Screensaver._mangalibrary_setup then return end
    local setup = Screensaver.setup
    Screensaver._mangalibrary_setup = setup
    Screensaver.setup = function(ss, ...)
        local result = setup(ss, ...)
        local ok, err = pcall(Sleep.apply, app, ss)
        if not ok then require("logger").warn("mangalibrary sleep screen", err) end
        return result
    end
end

return Sleep
