-- End-to-end volume queue smoke in KOReader's native Linux runtime.
local root = assert(arg[1], "Pass repository root")
local lfs = require("libs/libkoreader-lfs")
local base = os.tmpname(); os.remove(base); assert(lfs.mkdir(base))
G_reader_settings = require("luasettings"):open(base .. "/global")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local LuaSettings = require("luasettings")
local Queue = dofile(root .. "/plugins/mangalibrary.koplugin/queue.lua")
local Zip = dofile(root .. "/plugins/mangalibrary.koplugin/zip.lua")
local settings = LuaSettings:open(base .. "/queue")
local source = { id = "example", pages = function(_, _, chapter)
    return { { url = "https://example.org/" .. chapter.id } }
end }
local manga = { id = "m1", title = "Example" }
local chapters = {}
for i = 4, 1, -1 do
    chapters[#chapters + 1] = { id = "c" .. i, title = "Chapter " .. i, number = i }
end
local library = { ["example:m1"] = { source = source.id, manga = manga, downloads = {} } }
local fake_download = { run = function(_, _, _, chapter, _, _)
    local folder = base .. "/Example"
    if not lfs.attributes(folder) then assert(lfs.mkdir(folder)) end
    local page = folder .. "/page-" .. chapter.id .. ".jpg"
    local f = assert(io.open(page, "wb")); f:write("page " .. chapter.id); f:close()
    local path = folder .. "/Chapter " .. chapter.number .. ".cbz"
    Zip.write(path, { { path = page, name = "0001.jpg" } })
    os.remove(page)
    return path
end }
local queue = Queue.new{ settings = settings, library = library,
    sources = { example = source }, download = fake_download,
    http_factory = function() return {} end, root = function() return base end }
local eggs = {
    { id = "e1", title = "Egg 1", number = 1 },
    { id = "e2", title = "Egg 2", number = 2 },
    { id = "e234", title = "Egg 234", number = 234 },
    { id = "e235", title = "Egg 235", number = 235 },
}
local earliest = queue:selectVolume(source, manga, eggs, nil, 2)
assert(earliest[1].id == "e1" and earliest[2].id == "e2",
    "volume selects earliest named chapters even when source lists oldest first")
local gaps = Queue.numberGaps({ eggs[2], eggs[3] })
assert(#gaps == 1 and gaps[1].first == 3 and gaps[1].last == 233,
    "volume preview identifies missing numeric chapters")
assert(#Queue.numberGaps({ { number = 1 }, { number = 1.5 }, { number = 2 } }) == 0,
    "fractional chapters do not raise false gap warnings")
local first, first_selected = queue:enqueueVolume(source, manga, chapters,
    library["example:m1"], 2)
local second, second_selected = queue:enqueueVolume(source, manga, chapters,
    library["example:m1"], 2)
assert(first.kind == "volume" and second.kind == "volume")
assert(first_selected[1].id == "c1" and first_selected[2].id == "c2")
assert(second_selected[1].id == "c3" and second_selected[2].id == "c4")
assert(queue:enqueueVolume(source, manga, chapters, library["example:m1"], 2) == nil,
    "queued groups are reserved")
assert(not pcall(queue.enqueueVolume, queue, source, manga, chapters, nil, 21),
    "volume count is bounded")
queue:list()[1].status, first.status = "failed", "failed"
assert(queue:retry(first.id) and queue:list()[1].status == "queued"
    and first.status == "queued", "retrying a volume revives failed dependencies")
queue:start()
UIManager:show(require("ui/widget/infomessage"):new{ text = "Volume queue smoke" })
local ticks = 0
local function observe()
    ticks = ticks + 1
    if first.status == "done" and second.status == "done" then
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(0.03, observe)
end
UIManager:scheduleIn(0.03, observe)
UIManager:scheduleIn(20, function() error("Volume queue timed out") end)
UIManager:run()
assert(first.status == "done" and second.status == "done" and first.path ~= second.path)
assert(first.path:find("Volume 01", 1, true) and second.path:find("Volume 02", 1, true))
assert(lfs.attributes(first.path) and lfs.attributes(second.path))
local entry = library["example:m1"]
for i = 1, 4 do
    local record = assert(entry.downloads["c" .. i])
    assert(record.path == (i <= 2 and first.path or second.path))
    assert(record.volume_member == "Chapter " .. i)
end
local none = queue:enqueueVolume(source, manga, chapters, entry, 2)
assert(none == nil, "finished volume members are not selected twice")
local next_unread = queue:enqueueNextUnread(source, manga, chapters, entry, 2)
assert(#next_unread == 0, "download-next action tolerates volume jobs")
queue:list()[1].path, queue:list()[1].message = base .. "/old-chapter.cbz", "Downloaded"
queue:_save() -- emulate a device upgraded after the earlier manual volume builder
local reopened = Queue.new{ settings = LuaSettings:open(base .. "/queue"),
    library = library, sources = { example = source }, download = fake_download }
assert(reopened:list()[3].status == "done" and reopened:list()[6].status == "done",
    "completed volume jobs are durable")
assert(reopened:list()[1].path == first.path and reopened:list()[1].message == "In volume",
    "old chapter queue path migrates to its published volume")
assert(ticks > 4, "UI stayed responsive during workers")
print("VOLUME_QUEUE_MANIFEST=" .. base)
print("volume queue: reservation, two volumes, persistence, mapping, 20-chapter bound passed")
