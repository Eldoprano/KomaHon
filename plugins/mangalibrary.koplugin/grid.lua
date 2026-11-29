-- A small, native KOReader catalogue view. Only the visible page is built.
-- Callers provide local cover_path files; rendering never makes HTTP requests.
--
-- Grid:new{
--   title = "Library", items = {{ title = "...", cover_path = "/...jpg",
--       status = "3 saved", subtitle = "WeebCentral" }},
--   tab = "Library", has_next = false,
--   layout_mode = "covers" or "list", -- list shows title, subtitle and status
--   on_select = function(item) ... end,
--   on_tab = function(tab) ... end,
--   on_more = function(next_page) ... end, -- optional remote result pagination
-- }
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")

local Screen = Device.screen
local TABS = { "Library", "Browse", "Downloads", "Categories" }
local Grid = InputContainer:extend{
    title = "Manga Library",
    items = nil,
    tab = "Library",
    columns = nil,
    layout_mode = "covers",
    page = 1,
    has_next = false,
    covers_fullscreen = true,
}

-- Pure layout calculation, also useful for checking small screens without a UI.
function Grid.layout(width, height, requested_columns, layout_mode)
    assert(width > 0 and height > 0, "screen dimensions required")
    local margin = math.max(12, math.floor(width * 0.025))
    local gap = math.max(12, math.floor(width * 0.018))
    local list_mode = layout_mode == "list"
    local columns = list_mode and 1 or math.max(1,
        math.min(3, requested_columns or (width >= 600 and 3 or 2)))
    local header_h = math.max(62, math.floor(height * 0.075))
    local nav_h = math.max(68, math.floor(height * 0.07))
    local pager_h = math.max(50, math.floor(height * 0.05))
    local content_h = height - header_h - nav_h - pager_h - 2 * margin
    -- Two rows leave room for genuinely portrait covers on the 758x1024 Glo.
    local rows = list_mode and math.max(1, math.min(8,
            math.floor((content_h + gap) / (88 + gap))))
        or math.max(1, math.min(2,
            math.floor((content_h + gap) / (260 + gap))))
    local card_h = math.floor((content_h - gap * (rows - 1)) / rows)
    local card_w = math.floor((width - 2 * margin - gap * (columns - 1)) / columns)
    return {
        width = width, height = height, margin = margin, gap = gap,
        columns = columns, rows = rows, card_w = card_w, card_h = card_h,
        layout_mode = list_mode and "list" or "covers",
        header_h = header_h, pager_h = pager_h, nav_h = nav_h,
        page_size = columns * rows,
        cards_y = header_h + margin,
        pager_y = height - nav_h - pager_h,
        nav_y = height - nav_h,
    }
end

local function text_widget(text, width, height, size, bold, align)
    return TextBoxWidget:new{
        text = tostring(text or ""), width = width, height = height,
        face = Font:getFace("cfont", size), bold = bold,
        alignment = align or "left", line_height = 0.1,
        height_overflow_show_ellipsis = true,
    }
end

function Grid:init()
    self.items = self.items or {}
    self.page = math.max(1, math.floor(tonumber(self.page) or 1))
    self.layout_info = Grid.layout(Screen:getWidth(), Screen:getHeight(),
        self.columns, self.layout_mode)
    self.dimen = Geom:new{ x = 0, y = 0,
        w = self.layout_info.width, h = self.layout_info.height }
    self.ges_events.Tap = { GestureRange:new{ ges = "tap", range = self.dimen } }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
        self.key_events.NextPage = { { Device.input.group.PgFwd } }
        self.key_events.PrevPage = { { Device.input.group.PgBack } }
    end
    self:_buildPage()
end

function Grid:_clearPage()
    if self.drawables then
        for _, drawable in ipairs(self.drawables) do
            drawable.widget:free(true)
        end
    end
    self.drawables = {}
    self.cards = {}
end

function Grid:_add(widget, x, y)
    self.drawables[#self.drawables + 1] = { widget = widget, x = x, y = y }
end

function Grid:_buildPage()
    self:_clearPage()
    local l = self.layout_info
    local first = (self.page - 1) * l.page_size + 1
    local last = math.min(#self.items, first + l.page_size - 1)
    for index = first, last do
        local item = self.items[index]
        local slot = index - first
        local col, row = slot % l.columns, math.floor(slot / l.columns)
        local x = l.margin + col * (l.card_w + l.gap)
        local y = l.cards_y + row * (l.card_h + l.gap)
        if l.layout_mode == "list" then
            local inset = math.max(12, math.floor(l.card_w * 0.025))
            local text_w = l.card_w - 2 * inset
            self:_add(text_widget(item.title or "Untitled", text_w, 31, 21, true),
                x + inset, y + 6)
            if item.subtitle and item.subtitle ~= "" then
                self:_add(text_widget(item.subtitle, text_w, 27, 18, false),
                    x + inset, y + 36)
            end
            if item.status and item.status ~= "" then
                self:_add(text_widget(item.status, text_w, 24, 16, false),
                    x + inset, y + l.card_h - 29)
            end
        else
            local inset = math.max(8, math.floor(l.card_w * 0.035))
            local cover_w = l.card_w - 2 * inset
            local cover_h = math.min(l.card_h - 85,
                math.floor(cover_w * 1.42))
            local cover_path = item.cover_path
            local has_cover = type(cover_path) == "string"
                and lfs.attributes(cover_path, "mode") == "file"
            if has_cover then
                self:_add(ImageWidget:new{ file = cover_path, width = cover_w,
                    height = cover_h, scale_factor = 0, file_do_cache = false },
                    x + inset, y + inset)
            else
                local fallback_h = math.min(100, cover_h - 2 * inset)
                self:_add(text_widget(item.title or "Untitled", cover_w - 2 * inset,
                    fallback_h, 23, true, "center"),
                    x + 2 * inset, y + math.floor((cover_h - fallback_h) / 2) + inset)
            end
            local title_y = y + cover_h + 2 * inset
            if has_cover then
                self:_add(text_widget(item.title or "Untitled", cover_w, 45, 20, true),
                    x + inset, title_y)
            end
            local detail = item.status or item.subtitle or ""
            if detail ~= "" then
                self:_add(text_widget(detail, cover_w, 28, 15, false),
                    x + inset, title_y + (has_cover and 45 or 8))
            end
        end
        self.cards[#self.cards + 1] = { x = x, y = y, w = l.card_w, h = l.card_h,
            item = item }
    end
    self:_add(text_widget("‹", 50, 44, 31, true, "center"), l.margin, 8)
    local action = self.header_action or (self.tab == "Browse" and self.on_header and "Search")
    local action_w = action and 116 or 0
    self:_add(text_widget(self.title, l.width - 2 * l.margin - 55 - action_w, 40, 28, true),
        l.margin + 55, 12)
    if action then
        self:_add(text_widget(action, action_w, 40, 18, true, "right"),
            l.width - l.margin - action_w, 18)
    end
    if #self.items == 0 then
        self:_add(text_widget(self.empty_text or "No manga here yet.",
            l.width - 2 * l.margin, 100, 22, false, "center"),
            l.margin, l.cards_y + 40)
    end
    local total_pages = math.max(1, math.ceil(#self.items / l.page_size))
    local page_label = self.has_next and string.format("Page %d  •  more results", self.page)
        or string.format("Page %d of %d", self.page, total_pages)
    self:_add(text_widget(page_label, math.floor(l.width * 0.54), 40, 18,
        false, "center"), math.floor(l.width * 0.23), l.pager_y + 5)
    self:_add(text_widget("‹ Prev", math.floor(l.width * 0.21), 40, 18, true),
        l.margin, l.pager_y + 5)
    self:_add(text_widget("Next ›", math.floor(l.width * 0.21), 40, 18,
        true, "right"), l.width - l.margin - math.floor(l.width * 0.21),
        l.pager_y + 5)
    local tab_width = l.width / #TABS
    for i, tab in ipairs(TABS) do
        self:_add(text_widget(tab, math.floor(tab_width - 8), 48,
            tab == self.tab and 20 or 18, tab == self.tab, "center"),
            math.floor((i - 1) * tab_width + 4), l.nav_y + 15)
    end
end

function Grid:paintTo(bb, x, y)
    local l = self.layout_info
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, l.width, l.height, Blitbuffer.COLOR_WHITE)
    bb:paintRect(x, y + l.header_h - 1, l.width, 1, Blitbuffer.COLOR_GRAY)
    bb:paintRect(x, y + l.pager_y, l.width, 1, Blitbuffer.COLOR_GRAY)
    bb:paintRect(x, y + l.nav_y, l.width, 2, Blitbuffer.COLOR_BLACK)
    for _, card in ipairs(self.cards) do
        bb:paintBorder(x + card.x, y + card.y, card.w, card.h, 1,
            Blitbuffer.COLOR_GRAY)
    end
    local tab_width = l.width / #TABS
    for i, tab in ipairs(TABS) do
        if tab == self.tab then
            bb:paintRect(x + math.floor((i - 1) * tab_width), y + l.nav_y,
                math.floor(tab_width), 5, Blitbuffer.COLOR_BLACK)
        end
    end
    for _, drawable in ipairs(self.drawables) do
        drawable.widget:paintTo(bb, x + drawable.x, y + drawable.y)
    end
end

function Grid:_page(delta)
    local target = self.page + delta
    local total = math.max(1, math.ceil(#self.items / self.layout_info.page_size))
    if target < 1 then return true end
    if target > total then
        if delta > 0 and self.has_next and self.on_more then
            self.on_more(target)
        end
        return true
    end
    self.page = target
    self:_buildPage()
    UIManager:setDirty(self, "ui")
    if self.on_visible then self.on_visible(self:visibleItems()) end
    return true
end

function Grid:visibleItems()
    local l = self.layout_info
    local first = (self.page - 1) * l.page_size + 1
    local visible = {}
    for i = first, math.min(#self.items, first + l.page_size - 1) do
        visible[#visible + 1] = self.items[i]
    end
    return visible
end

-- Use after a cover download or refreshed search results. This touches only
-- the visible page, so stale images are freed before new ones are loaded.
function Grid:refresh(items)
    if self.closed then return end
    if items then self.items = items end
    self.page = math.min(self.page,
        math.max(1, math.ceil(#self.items / self.layout_info.page_size)))
    self:_buildPage()
    UIManager:setDirty(self, "ui")
end

function Grid:onNextPage() return self:_page(1) end
function Grid:onPrevPage() return self:_page(-1) end
function Grid:onClose()
    if self.on_back then self.on_back() else UIManager:close(self) end
    return true
end
function Grid:onCloseWidget()
    if self.closed then return end
    self.closed = true
    if self.on_close then self.on_close() end
end

function Grid:onTap(_, ges)
    local l = self.layout_info
    local px, py = ges.pos.x - self.dimen.x, ges.pos.y - self.dimen.y
    if py >= l.nav_y then
        local index = math.min(#TABS, math.max(1, math.floor(px / (l.width / #TABS)) + 1))
        if self.on_tab then self.on_tab(TABS[index]) end
        return true
    end
    if py >= l.pager_y then
        if px < l.width * 0.25 then return self:_page(-1) end
        if px > l.width * 0.75 then return self:_page(1) end
        return true
    end
    if py < l.header_h then
        if px < l.width * 0.18 then return self:onClose() end
        if px >= l.width - l.margin - 130 and self.on_header then self.on_header() end
        return true
    end
    for _, card in ipairs(self.cards) do
        if px >= card.x and px < card.x + card.w
            and py >= card.y and py < card.y + card.h then
            if self.on_select then self.on_select(card.item) end
            return true
        end
    end
    return true
end

function Grid:free(full)
    self:_clearPage()
    InputContainer.free(self, full)
end

return Grid
