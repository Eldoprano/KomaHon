-- The About box (More → About, Settings → About): logo, version, credits.
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local Screen = require("device").screen

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local LOGO = HERE .. "../assets/about_logo.png"

local About = {}

function About.text(app)
    return "KomaHon " .. app.VERSION .. "\n" ..
        "A Mihon-style manga app for KOReader.\n" ..
        "Created by Eldoprano and Claude.\n\n" ..
        #app:sourceList() .. " sources · " .. #app:favorites() .. " manga in library"
end

function About.show(app)
    local text = About.text(app)
    local image
    local ok, RenderImage = pcall(require, "ui/renderimage")
    if ok then
        local side = Screen:scaleBySize(110)
        local ok2, bb = pcall(RenderImage.renderImageFile, RenderImage, LOGO, false, side, side)
        if ok2 then image = bb end
    end
    local msg
    msg = InfoMessage:new{
        text = text,
        image = image,
        image_width = image and image:getWidth() or nil,
        image_height = image and image:getHeight() or nil,
        show_icon = image ~= nil,
        dismiss_callback = function()
            if image then image:free(); image = nil end
        end,
    }
    UIManager:show(msg)
    return msg
end

return About
