-- KomaHon's sleep and power-off screen (setting "Sleep screen"):
-- In incognito mode "page" and "page_always" show the logo.
--   page  in the reader, the page on screen stays with the sleep message
--         (KOReader's "Leave screen as-is"); on a manga page, that manga's
--         cover; on any other KomaHon screen (menus, lists), the logo
--   page_always  the same, but an NSFW manga's page or cover stays too
--   logo  the KomaHon logo
--   name  the "komahon" lettering
--   text  a white screen with the sleep message
-- With "page", an NSFW manga (open in the reader, or its manga page on
-- screen) never stays on screen: it turns into the logo.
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

-- An entry counts as NSFW when its source is flagged 18+ (by the Mihon
-- extension, or it was one of the removed 18+ sources), the manga itself was
-- marked (`manga.nsfw`), or one of its genres is an adult one.
function Sleep.isNsfw(app, entry)
    if type(entry) ~= "table" then return false end
    local source = app.sources and app.sources[entry.source]
    if not source and app.removedSources then source = app:removedSources().get(entry.source) end
    if source and source.nsfw == true then return true end
    local manga = entry.manga or {}
    if manga.nsfw == true then return true end
    for _, genre in ipairs(type(manga.genres) == "table" and manga.genres or {}) do
        if ADULT_GENRES[tostring(genre):lower():match("^%s*(.-)%s*$")] then return true end
    end
    return false
end

-- Whether KomaHon is in use, the manga in use, and where:
-- "reader", "manga" (its manga page) or "screen" (any other KomaHon screen).
function Sleep.current(app)
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    if reader and reader.document then
        local _, entry = Reading.current(app, reader)
        return entry ~= nil, entry, "reader"
    end
    local top = app.top and app:top()
    if not top or top.closed then return false end
    if top.name == "mangalibrary_manga" and top.entry then return true, top.entry, "manga" end
    return true, top.entry, "screen"
end

-- The effective mode for this sleep ("page", "cover", "logo", "name",
-- "text"), or nil to leave KOReader alone. For "cover", also its file.
function Sleep.mode(app)
    local active, entry, where = Sleep.current(app)
    if not active then return nil end
    local mode = app:pref("sleep_screen") or "page"
    if mode ~= "page" and mode ~= "page_always" then return mode end
    -- Incognito mode: never a book page or cover on the sleep screen.
    if app:pref("incognito") then return "logo" end
    if mode == "page" and Sleep.isNsfw(app, entry) then return "logo" end
    if where == "reader" then return "page" end
    if where == "manga" then
        local cover = app.coverPath and app:coverPath(entry)
        if cover and require("libs/libkoreader-lfs").attributes(cover, "mode") == "file" then
            return "cover", cover
        end
    end
    return "logo" -- menus and lists make a poor sleep screen
end

-- Change what Screensaver:setup chose (ss is the Screensaver module).
function Sleep.apply(app, ss)
    if not ss.ui then return end
    local mode, file = Sleep.mode(app)
    if not mode then return end
    ss.image = nil
    ss.overlay_message = nil -- the message below says "Powered off" already
    ss.show_message = true
    if mode == "logo" or mode == "name" or mode == "cover" then
        ss.screensaver_type = "random_image" -- an image file, fitted to the screen
        ss.image_file = mode == "cover" and file or mode == "logo" and Sleep.LOGO or Sleep.NAME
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
