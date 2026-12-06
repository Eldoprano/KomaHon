-- Cut white borders off manga pages. KOReader's own auto crop asks MuPDF
-- for the "used" area, and MuPDF reports a whole scanned image as used, so
-- it never trims anything on a CBZ. This looks at a small rendering of the
-- page instead (about 160 px wide, a few tens of ms on a Kobo, once per page)
-- and tells the zoom code where the content is.
--
-- A row or column counts as border when at most `noise` (a fraction) of its
-- pixels are not white: dust, a scan edge line or a page number does not stop
-- the crop. The area outside the crop stays white (the reader background).
local Crop = {}

Crop.WIDTH = 160          -- rendering width used for the search
Crop.WHITE = 215          -- gray at or above this is white (0-255)
Crop.PAD = 0.01           -- white margin kept around the content (of the page)
Crop.MIN_GAIN = 0.02      -- cropping less than this (of a side) is not worth it
Crop.MIN_KEEP = 0.35      -- content smaller than this (of a side): a nearly blank page, leave it
Crop.NOISE = { 0, 0.01, 0.02, 0.05, 0.10 }

-- get(x, y) -> gray 0-255, x in 0..w-1, y in 0..h-1. Returns the content box
-- as fractions { x0, y0, x1, y1 } of the page, or nil for "do not crop".
function Crop.bounds(get, w, h, noise)
    noise = noise or 0.02
    local rows, cols = {}, {}
    for x = 1, w do cols[x] = 0 end
    for y = 1, h do
        local n = 0
        for x = 1, w do
            if get(x - 1, y - 1) < Crop.WHITE then
                n = n + 1
                cols[x] = cols[x] + 1
            end
        end
        rows[y] = n
    end
    local row_max, col_max = noise * w, noise * h
    local top, bottom, left, right
    for y = 1, h do if rows[y] > row_max then top = y; break end end
    if not top then return nil end -- blank page
    for y = h, 1, -1 do if rows[y] > row_max then bottom = y; break end end
    for x = 1, w do if cols[x] > col_max then left = x; break end end
    for x = w, 1, -1 do if cols[x] > col_max then right = x; break end end
    if not (left and right) then return nil end
    local x0 = math.max(0, (left - 1) / w - Crop.PAD)
    local x1 = math.min(1, right / w + Crop.PAD)
    local y0 = math.max(0, (top - 1) / h - Crop.PAD)
    local y1 = math.min(1, bottom / h + Crop.PAD)
    if x1 - x0 < Crop.MIN_KEEP or y1 - y0 < Crop.MIN_KEEP then return nil end
    if x0 < Crop.MIN_GAIN and 1 - x1 < Crop.MIN_GAIN and y0 < Crop.MIN_GAIN and 1 - y1 < Crop.MIN_GAIN then
        return nil
    end
    return { x0 = x0, y0 = y0, x1 = x1, y1 = y1 }
end

-- The content box of a page of an open document, in page units (what
-- Document:getUsedBBox returns), or the whole page.
function Crop.pageBBox(doc, pageno, noise)
    local size = doc:getNativePageDimensions(pageno)
    local whole = { x0 = 0, y0 = 0, x1 = size.w, y1 = size.h }
    local ok, tile = pcall(doc.renderPage, doc, pageno, nil, Crop.WIDTH / size.w, 0, 1.0, 1.0)
    local bb = ok and tile and tile.bb
    if not bb then return whole end
    local w, h = bb:getWidth(), bb:getHeight()
    local box = Crop.bounds(function(x, y) return bb:getPixel(x, y):getColor8().a end, w, h, noise)
    if not box then return whole end
    return { x0 = box.x0 * size.w, y0 = box.y0 * size.h, x1 = box.x1 * size.w, y1 = box.y1 * size.h }
end

-- Switch the search on or off for an open document.
function Crop.install(doc, on, noise)
    if not doc or not doc.getUsedBBox then return end
    if on then
        if doc.koma_noise ~= noise then doc.koma_bboxes = {} end
        doc.koma_noise = noise
        if doc.koma_bbox_hook then return end
        doc.koma_bbox_hook = true
        doc.koma_bboxes = {}
        doc.koma_used_bbox = doc.getUsedBBox
        doc.getUsedBBox = function(self, pageno)
            local b = self.koma_bboxes[pageno]
            if not b then
                b = Crop.pageBBox(self, pageno, self.koma_noise)
                self.koma_bboxes[pageno] = b
            end
            return b
        end
    elseif doc.koma_bbox_hook then
        doc.getUsedBBox = doc.koma_used_bbox
        doc.koma_bbox_hook, doc.koma_bboxes = nil, nil
    end
end

return Crop
