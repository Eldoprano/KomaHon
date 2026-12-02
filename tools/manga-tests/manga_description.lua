-- The description viewer on the manga page: Close only, no Find button.
-- Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "description")
local check = H.check
local MangaScreen = dofile(root .. "/plugins/mangalibrary.koplugin/ui/manga.lua")
local UIManager = require("ui/uimanager")
local shown
UIManager.show = function(_, w) shown = w end
local self = { entry = { manga = { title = "T", genres = { "A" }, url = "u" } } }
local viewer = MangaScreen.showDescription(self, "Long text")
check(shown == viewer, "the viewer is shown")
local texts = {}
local function walk(t, depth)
    if type(t) ~= "table" or depth > 8 then return end
    if type(t.text) == "string" then texts[#texts + 1] = t.text end
    for _, v in pairs(t) do walk(v, depth + 1) end
end
walk(viewer.button_table and viewer.button_table.buttons or {}, 0)
local joined = table.concat(texts, "|")
check(joined:find("Close", 1, true), "Close button")
check(not joined:find("Find", 1, true), "no Find button: " .. joined)
print("description: " .. H.count .. " checks passed")
os.exit(0)
