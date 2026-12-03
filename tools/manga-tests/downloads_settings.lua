-- Moving downloads to another place, the download order of a chapter read
-- online, the merged download settings and the incognito icon. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-downloads-settings-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP .. "/onboard " .. TMP .. "/sd")
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end
local lfs = require("libs/libkoreader-lfs")
local Storage = dofile(root .. "/plugins/mangalibrary.koplugin/storage.lua")
local Download = dofile(root .. "/plugins/mangalibrary.koplugin/download.lua")
local function write(path, text) local f = assert(io.open(path, "wb")); f:write(text); f:close() end
local function read(path) local f = io.open(path, "rb"); if not f then return nil end local t = f:read("*a"); f:close(); return t end

-- Page order: the page, the next, the one before, then forward, then the rest.
do
    local done, order = {}, {}
    while true do
        local n = Download.nextPage(done, 8, 5)
        if not n then break end
        order[#order + 1] = n; done[n] = true
    end
    check(table.concat(order, ",") == "5,6,4,7,8,3,1,2" or table.concat(order, ",") == "5,6,4,7,8,1,2,3", "order " .. table.concat(order, ","))
    done = { [4] = true, [5] = true }
    check(Download.nextPage(done, 8, 5) == 6 and Download.nextPage({ [5] = true, [6] = true, [4] = true }, 8, 5) == 7, "forward keeps one behind")
    check(Download.nextPage({ [1] = true }, 1, 1) == nil, "nothing left")
    -- The queue keeps the start page of a chapter read online.
    local source = { id = "src", name = "S" }
    local item = app.queue:enqueue(source, { id = "m", title = "M" }, { id = "c8", title = "C8" }, { temporary = true, start_page = 8 })
    check(item.start_page == 8, "queue item remembers the page to start at")
    local plain = app.queue:enqueue(source, { id = "m", title = "M" }, { id = "c9", title = "C9" }, { temporary = true, start_page = 1 })
    check(plain.start_page == nil, "page 1 is the normal order")
    local entry = app:entry("src", { id = "m", title = "M" })
    entry.last_page = { c8 = 8 }
    check(app:resumePage(entry, "c8") == 8 and app:resumePage(entry, "c9") == nil, "resume page")
    entry.read = { c8 = true }
    check(app:resumePage(entry, "c8") == nil, "a finished chapter starts at page 1")
end

-- Download settings: one pref each.
do
    check(app:pref("download_ahead") == "auto" and app:pref("keep_read_chapters") == 3, "defaults")
    app:open("options", { kind = "storage" })
    local s = app:top()
    local function row(title) for _, r in ipairs(s.rows) do if r.title == title then return r end end end
    check(row("After reading").subtitle == "Keep the last 3 read" and row("Download ahead").subtitle == "Automatic", "current values shown")
    check(not row("Preload next chapters while reading") and not row("Delete chapters after reading"), "old rows gone")
    app:setPref("keep_read_chapters", 0); app:setPref("download_ahead", 4)
    s:refresh()
    check(row("After reading").subtitle == "Delete when I leave the chapter" and row("Download ahead").subtitle == "4 chapters", "subtitles follow the change")
    app:setPref("keep_read_chapters", 3); app:setPref("download_ahead", "auto")
    app:pop()
end

-- Default place: the SD card when one is in.
do
    local card = false
    local real = Storage.volumes
    Storage.volumes = function()
        local v = { { id = "device", folder = "/mnt/onboard/Manga", root = "/mnt/onboard", free = 1, total = 1 } }
        if card then v[2] = { id = "sd", folder = "/mnt/sd/Manga", root = "/mnt/sd", free = 1, total = 1 } end
        return v
    end
    check(Storage.defaultFolder() == "/mnt/onboard/Manga", "no card: the device")
    card = true
    check(Storage.defaultFolder() == "/mnt/sd/Manga", "card in: the SD card")
    Storage.volumes = real
end

-- Moving downloads.
do
    local old, new = TMP .. "/old", TMP .. "/new"
    os.execute("mkdir -p " .. old .. "/m1 " .. old .. "/m2")
    write(old .. "/m1/a.cbz", string.rep("a", 1000)); write(old .. "/m1/.b.pages-x", "partial"); write(old .. "/m2/c.cbz", string.rep("c", 500))
    app.settings:saveSetting("download_dir", old)
    local e1 = app:entry("src", { id = "mv", title = "Mv" })
    e1.downloads = { ["1"] = { path = old .. "/m1/a.cbz" }, ["2"] = { path = old .. "/m2/c.cbz" } }
    app.queue.items = { { id = "q1", status = "done", path = old .. "/m2/c.cbz", chapter = { id = "2" }, manga = { id = "mv" } } }
    local plan = app:planMove(new)
    check(plan and #plan.files == 3 and plan.bytes == 1507 and plan.chapters == 2 and not plan.missing, "plan: files, size, chapters")
    -- Not enough room on the target.
    local real_space = Storage.space
    Storage.space = function(p) if p:find("/new", 1, true) then return { total = 10 * 1024 ^ 2, free = 1024 } end return real_space(p) end
    local small = app:planMove(new)
    check(small.missing and small.missing > 0, "too little room is reported")
    Storage.space = real_space
    -- Refused while a download runs.
    local running = app.queue.running
    app.queue.running = function() return 1 end
    local refused, why = app:planMove(new)
    check(refused == nil and why:find("running"), "refused while downloads run")
    app.queue.running = running
    -- Move; stop half way and check the paths still open.
    local done, err
    for _ = 1, 2 do done, err = app:moveStep(plan) end
    check(not done and not err, "two files moved")
    local open_ok = 0
    for _, r in pairs(e1.downloads) do if lfs.attributes(r.path, "mode") == "file" then open_ok = open_ok + 1 end end
    check(open_ok == 2, "every stored path opens in the middle of a move")
    repeat done, err = app:moveStep(plan) until done or err
    check(done and not err, "move finished " .. tostring(err))
    check(read(new .. "/m1/a.cbz") == string.rep("a", 1000) and read(new .. "/m1/.b.pages-x") == "partial", "files arrived whole")
    check(e1.downloads["1"].path == new .. "/m1/a.cbz" and e1.downloads["2"].path == new .. "/m2/c.cbz", "library paths follow")
    check(app.queue.items[1].path == new .. "/m2/c.cbz", "queue paths follow")
    check(lfs.attributes(old, "mode") == nil, "emptied old folders are gone")
    -- Same volume: files are renamed.
    Storage.volumes = function() return { { id = "device", root = TMP, folder = old, free = 1, total = 1 } } end
    app.settings:saveSetting("download_dir", new)
    local back = app:planMove(old)
    check(back.same_volume and not back.missing, "same volume needs no room")
    repeat done, err = app:moveStep(back) until done or err
    check(done and read(old .. "/m1/a.cbz") and e1.downloads["1"].path == old .. "/m1/a.cbz", "renamed back")
end

-- The incognito icon: same slot as the other icons; a tap offers to turn it off.
do
    app:setPref("incognito", true)
    app:showTab("library")
    local top = app:top()
    local asked
    app.confirm = function(_, text, _, ok) asked = { text = text, ok = ok } end
    local icon
    for _, op in ipairs(top.ops) do
        if op.kind == "widget" and op.widget.file and op.widget.file:find("incognito.svg", 1, true) then icon = op end
    end
    check(icon, "incognito icon drawn")
    local hit
    for _, h in ipairs(top.hits) do
        if h.x <= icon.x + 2 and h.x + h.w >= icon.x + top.m.icon - 2 and h.y == 0 and h.w < top.m.w / 2 then hit = h end
    end
    check(hit and math.abs((hit.x + hit.w / 2) - (icon.x + top.m.icon / 2)) <= 2, "tap area centred on the icon")
    hit.tap()
    check(asked and asked.text:find("Turn it off"), "tap asks to turn incognito off")
    asked.ok()
    check(app:pref("incognito") == false, "confirmed: incognito off")
end

app:closeAll()
app.queue:stop()
print("Download settings tests passed: " .. count .. " checks")
os.exit(0)
