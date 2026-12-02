-- Small text on e-ink: every text the main screens draw is at least
-- Kit.MIN_FONT and black or a dark gray (never lighter than 0x55; white
-- only on black). Run via run.py.
local root = assert(arg[1], "Pass repository root")
local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "readability")
local app, check = H.app, H.check
local Kit = dofile(root .. "/plugins/mangalibrary.koplugin/ui/kit.lua")

check(Kit.MIN_FONT >= 14, "a minimum font size")
check(Kit.DARK:getColor8().a <= 0x55 and Kit.MID:getColor8().a <= 0x55, "text grays are dark")
check(Kit.DARK:getColor8().a < Kit.MID:getColor8().a, "and keep their order (secondary darker than read)")
check(Kit.face(11).orig_size == Kit.MIN_FONT and Kit.face(18).orig_size == 18, "small sizes are raised, others kept")

-- A manga with what the screens show in small type.
local entry = app:entry("src", { id = "m1", title = "Readable Manga", author = "Someone",
    description = "A long description of the manga, the kind of text that is read on the manga page. " ..
        "It goes on for a few lines so that the text box wraps it.",
    genres = { "Action", "Comedy" }, status = "ONGOING" }, true)
entry.chapters = {}
for n = 1, 5 do entry.chapters[n] = { id = "c" .. n, title = "Chapter " .. n, number = n, scanlator = "Group" } end
entry.read = { c1 = true }
app:setFavorite(entry, true)
app:setPref("library_display", "list")

local function scan(screen, what)
    local texts = 0
    for _, op in ipairs(screen.ops) do
        local w = op.kind == "widget" and op.widget
        if w and w.face and (type(w.text) == "string" or type(w.charlist) == "table") then
            texts = texts + 1
            local label = tostring(w.text or ""):sub(1, 40)
            check((w.face.orig_size or 0) >= Kit.MIN_FONT,
                what .. ": '" .. label .. "' is size " .. tostring(w.face.orig_size))
            local fg = w.fgcolor and w.fgcolor:getColor8().a or 0
            check(fg <= 0x55 or fg == 0xFF, what .. ": '" .. label .. "' is too light (" .. string.format("0x%02X", fg) .. ")")
        end
    end
    check(texts > 0, what .. " draws text")
end

app:showTab("library")
scan(app:top(), "library")
app:open("manga", { entry = entry })
scan(app:top(), "manga page")
app:pop()
for _, tab in ipairs({ "updates", "history", "more" }) do
    app:showTab(tab)
    scan(app:top(), tab)
end
app:open("options", { kind = "settings" })
scan(app:top(), "settings")
app:pop()
app:open("downloads")
scan(app:top(), "downloads")

print("readability: " .. H.count .. " checks passed")
os.exit(0)
