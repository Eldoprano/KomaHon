-- White border detection: synthetic pages, then a real chapter if present.
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open("/tmp/autocrop-settings.lua")
require("document/canvascontext"):init(require("device"))
local HERE = os.getenv("MANGA_REPO") .. "/plugins/mangalibrary.koplugin/"
local Crop = dofile(HERE .. "autocrop.lua")
local fails = 0
local function check(name, ok) if not ok then fails = fails + 1 end print((ok and "ok   " or "FAIL ") .. name) end
local function near(a, b) return math.abs(a - b) < 0.03 end

-- 100 x 100 page, content (dark) in x 20..79, y 10..89
local function page(extra)
    return function(x, y)
        if extra and extra(x, y) then return 0 end
        if x >= 20 and x < 80 and y >= 10 and y < 90 then return 0 end
        return 255
    end
end
local b = Crop.bounds(page(), 100, 100, 0.02)
check("finds the content box", b and near(b.x0, 0.19) and near(b.x1, 0.81) and near(b.y0, 0.09) and near(b.y1, 0.91))
-- a line along the left edge (a scan edge): 100 dark pixels in column 1
local edge = Crop.bounds(page(function(x) return x == 1 end), 100, 100, 0.02)
check("edge line stops the crop at 2%", edge and edge.x0 < 0.05)
local edge5 = Crop.bounds(page(function(x, y) return x == 1 and y % 50 == 0 end), 100, 100, 0.02)
check("a few specks are ignored", edge5 and near(edge5.x0, 0.19))
check("blank page left alone", Crop.bounds(function() return 255 end, 100, 100, 0.02) == nil)
check("full-bleed page left alone", Crop.bounds(function() return 0 end, 100, 100, 0.02) == nil)
check("tiny content left alone", Crop.bounds(function(x, y) return (x == 50 and y == 50) and 0 or 255 end, 100, 100, 0) == nil)
local zero = Crop.bounds(page(function(x, y) return x == 1 and y == 50 end), 100, 100, 0)
check("0% noise: one speck counts", zero and zero.x0 < 0.05)

-- install / uninstall on a fake document
local doc = { getUsedBBox = function() return "orig" end }
Crop.install(doc, true, 0.02)
check("hook replaces getUsedBBox", doc.getUsedBBox ~= nil and doc.koma_bbox_hook == true)
Crop.install(doc, false)
check("hook removed", doc.getUsedBBox(doc, 1) == "orig")

-- a real chapter (the first checkout has none: skipped)
local f = os.getenv("HOME") .. "/Projects/koreader/dist/kobo-manga/device-backup-2026-09-26-before-egg-order-update/sd-manga/Mitsudomoe/Egg 232.cbz"
local fh = io.open(f, "rb")
if fh then
    fh:close()
    local PdfDocument = require("document/pdfdocument")
    local d = PdfDocument:new{ file = f }
    local t0 = os.clock()
    local n, cropped = d:getPageCount(), 0
    for p = 1, n do
        local box = Crop.pageBBox(d, p, 0.02)
        local size = d:getNativePageDimensions(p)
        if box.x0 > 0 or box.y0 > 0 or box.x1 < size.w - 0.5 or box.y1 < size.h - 0.5 then cropped = cropped + 1 end
        print(string.format("  page %d: %.0f,%.0f - %.0f,%.0f of %.0f x %.0f", p, box.x0, box.y0, box.x1, box.y1, size.w, size.h))
    end
    print(string.format("  %d pages in %.0f ms", n, (os.clock() - t0) * 1000))
    check("real chapter: runs", n > 0)
end
os.exit(fails == 0 and 0 or 1)
