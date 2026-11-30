-- Settings pages (ui/options.lua) on a Kobo Clara screen (1072x1448):
-- everything drawn and everything tappable is on the screen, the pager row
-- with its page buttons ends at the bottom edge (above the footer buttons
-- when a page has them), rows never reach into the pager, and every row is
-- on some page. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("EMULATE_READER_W", "1072", 1)
ffi.C.setenv("EMULATE_READER_H", "1448", 1)
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "settings-layout")
local app, check = H.app, H.check
local Screen = require("device").screen
check(Screen:getWidth() == 1072 and Screen:getHeight() == 1448, "the test screen is a Kobo Clara's")

local function op_bottom(op)
    if op.kind == "widget" then
        local size = op.widget.getSize and op.widget:getSize()
        return op.y + (op.h or (size and size.h) or 0)
    end
    return op.y + (op.h or 0)
end

local function check_page(screen, what)
    local m = screen.m
    for _, op in ipairs(screen.ops) do
        check(op.y >= 0 and op_bottom(op) <= m.h, what .. ": drawn below the screen ("
            .. tostring(op.kind) .. " " .. tostring(op.widget and op.widget.text or "") .. " ends at " .. op_bottom(op) .. " of " .. m.h .. ")")
    end
    for _, hit in ipairs(screen.hits) do
        check(hit.y >= 0 and hit.y + hit.h <= m.h and hit.x + hit.w <= m.w + 1, what .. ": a tap area leaves the screen")
    end
end

local kinds = { "settings", "library_updates", "download_options", "storage", "data", "trackers", "languages",
    "library_display", "library_badges" }
local paged = 0
for _, kind in ipairs(kinds) do
    app:open("options", { kind = kind })
    local screen = app:top()
    check(screen.name and screen.rows and #screen.rows > 0, kind .. " opens with rows")
    local m = screen.m
    local footer_h = screen.footer and Screen:scaleBySize(60) or 0
    local pager_y = m.h - footer_h - m.pager_h
    local seen = 0
    for page = 1, screen.total_pages do
        screen.page = page
        screen:refresh()
        check_page(screen, kind .. " page " .. page)
        local label = string.format("%d / %d", page, screen.total_pages)
        local pager
        for _, op in ipairs(screen.ops) do
            if op.kind == "widget" and op.widget.text == label then pager = op end
        end
        check(pager and pager.y >= pager_y and pager.y < pager_y + m.pager_h, kind .. ": the pager row sits at the bottom")
        check(pager_y + m.pager_h + footer_h == m.h, kind .. ": pager and footer end at the bottom edge")
        -- Rows: tap areas as wide as the screen, above the pager.
        for _, hit in ipairs(screen.hits) do
            if hit.w == m.w and hit.y >= m.top_h then
                check(hit.y + hit.h <= pager_y, kind .. " page " .. page .. ": a row reaches into the pager")
                seen = seen + 1
            end
        end
        if page < screen.total_pages then
            -- The next-page buttons: whole, and they turn the page.
            local hit = H.hitAt(screen, m.w - m.edge - 5, pager_y + math.floor(m.pager_h / 2))
            check(hit and hit.y == pager_y and hit.h == m.pager_h, kind .. ": the last-page button is on the screen")
            local next_hit = H.hitAt(screen, m.w - m.edge - Screen:scaleBySize(54 + 10 + 27), pager_y + m.pager_h - 2)
            check(next_hit, kind .. ": the next-page button is tappable down to the bottom of the row")
            next_hit.tap()
            check(screen.page == page + 1, kind .. ": next page")
            paged = paged + 1
        end
    end
    local tappable = 0
    for _, row in ipairs(screen.rows) do if row.cb then tappable = tappable + 1 end end
    check(seen == tappable, kind .. ": every row is on a page (" .. seen .. " of " .. tappable .. ")")
    app:pop()
end
check(paged > 0, "at least one settings page has more than one page")

print("settings_layout: " .. H.count .. " checks passed")
os.exit(0)
