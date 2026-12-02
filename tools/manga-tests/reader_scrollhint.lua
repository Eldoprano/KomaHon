-- Vertical scrolling with Fit page: KomaHon's own note, shown once, until
-- tapped, never again. Fit width shows none. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "scrollhint")
local app, check = H.app, H.check
local Reading = dofile(root .. "/plugins/mangalibrary.koplugin/reading.lua")
local UIManager = require("ui/uimanager")

local shown = {}
local orig_show = UIManager.show
UIManager.show = function(_, w) shown[#shown + 1] = w end

local function fake_ui()
    local ui = { view = { page_scroll = false }, zooming = { modes = {} } }
    function ui.zooming:onSetZoomMode(m) self.modes[#self.modes + 1] = m end
    function ui:handleEvent() self.view.page_scroll = true end
    return ui
end

app:setPref("reader_fit", "width")
Reading.applyMode(app, fake_ui(), { viewer = "vertical" })
check(#shown == 0, "Fit width: no note")

app:setPref("reader_fit", "page")
local ui = fake_ui()
Reading.applyMode(app, ui, { viewer = "vertical" })
check(#shown == 1, "Fit page: the note shows")
check(shown[1].timeout == nil, "the note has no timeout: it stays until tapped")
check(ui.zooming.modes[#ui.zooming.modes] == "page", "Fit page is kept")
check(ui.zooming.modes[1] == "pagewidth", "page width while scrolling starts (KOReader's own 5 s note stays away)")
Reading.applyMode(app, fake_ui(), { viewer = "vertical" })
check(#shown == 1, "never again")
UIManager.show = orig_show
print("scrollhint: " .. H.count .. " checks passed")
os.exit(0)
