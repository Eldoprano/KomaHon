-- Official Linux KOReader runtime: SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv /repo/tools/manga-tests/queue.lua /repo
local root = assert(arg[1], "Pass repository root")
local settings_path = "/tmp/mangalibrary-queue-test-" .. tostring(os.time()) .. ".lua"
G_reader_settings = require("luasettings"):open(settings_path .. ".global")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local LuaSettings = require("luasettings")
local Queue = dofile(root .. "/plugins/mangalibrary.koplugin/queue.lua")
local settings = LuaSettings:open(settings_path)
local source = { id = "example", pages = function(_, _, chapter)
    return { { url = "https://example.org/" .. chapter.id } }
end }
local manga = { id = "m1", title = "Example" }
local chapters = {
    { id = "c4", title = "Chapter 4", number = 4 },
    { id = "c3", title = "Chapter 3", number = 3 },
    { id = "c2", title = "Chapter 2", number = 2 },
    { id = "c1", title = "Chapter 1", number = 1 },
}
local entry = { source = source.id, manga = manga, downloads = {}, read = { c1 = true } }
local picked, has_read = Queue.nextUnread(chapters, entry, 2)
assert(has_read and #picked == 2 and picked[1].id == "c2" and picked[2].id == "c3", "next unread order")
picked, has_read = Queue.nextUnread(chapters, { downloads = {} }, 2)
assert(not has_read and picked[1].id == "c1", "without read state, select oldest not downloaded")
assert(#Queue.nextUnread(chapters, entry, 0) == 0, "zero selection")

local library = {}
local output = settings_path .. ".cbz"
local download = { run = function(_, _, _, chapter, _, _, callback)
    local socket = require("socket")
    if chapter.id == "c3" then
        local marker = settings_path .. ".attempt"
        local previous = io.open(marker, "rb")
        if previous then previous:close()
        else
            local file = assert(io.open(marker, "wb")); file:write("1"); file:close()
            error("deliberate first-attempt failure")
        end
    end
    for i = 1, 3 do
        callback(i, 3, "Saved page " .. i)
        socket.sleep(0.25)
    end
    local path = output .. "." .. chapter.id
    local file = assert(io.open(path, "wb"))
    file:write("CBZ test payload")
    file:close()
    return path
end }
local queue = Queue.new{
    settings = settings, library = library, sources = { example = source },
    download = download, http_factory = function() return {} end,
    root = function() return "/tmp" end,
}
local selected = queue:enqueueNextUnread(source, manga, chapters, entry, 2)
assert(#selected == 2 and selected[1].id == "c2" and selected[2].id == "c3", "batch queue order")
assert(queue:enqueue(source, manga, chapters[3]).id == "1", "deduplicate chapter")
assert(#queue:list() == 2, "one row per chapter")
queue:start()
local keepalive = require("ui/widget/infomessage"):new{ text = "Queue test UI" }
UIManager:show(keepalive)
local ui_ticks, saw_progress, stage = 0, false, 1
local function observe()
    ui_ticks = ui_ticks + 1
    local first, second = queue:list()[1], queue:list()[2]
    if first.status == "downloading" and first.done > 0 then saw_progress = true end
    if stage == 1 and first.status == "done" and second.status == "failed" then
        assert(library["example:m1"].downloads.c2.path == output .. ".c2", "parent committed finished archive")
        assert(second.error:find("deliberate first%-attempt failure"), "failure visible in queue")
        assert(queue:retry(second.id), "retry failed item")
        stage = 2
    elseif stage == 2 and second.status == "done" then
        queue:enqueue(source, manga, chapters[1])
        stage = 3
    elseif stage == 3 and queue:list()[3].status == "downloading" and queue:list()[3].done > 0 then
        assert(queue:cancel(queue:list()[3].id), "cancel active worker")
        stage = 4
    elseif stage == 4 and not queue.worker then
        assert(queue:list()[3].status == "cancelled", "cancelled worker stayed cancelled")
        queue:enqueue(source, manga, { id = "c5", title = "Chapter 5", number = 5 })
        stage = 5
    elseif stage == 5 and queue:list()[4].status == "downloading" and queue:list()[4].done > 0 then
        assert(queue:hasPending() and queue:activeCount() == 1, "active queue introspection")
        queue:stop()
        assert(queue:list()[4].status == "queued", "exit pauses active job")
        stage = 6
    elseif stage == 6 and not queue.worker then
        UIManager:quit()
        return
    end
    UIManager:scheduleIn(0.03, observe)
end
UIManager:scheduleIn(0.03, observe)
UIManager:scheduleIn(8, function() error("Queue UI smoke timed out") end)
UIManager:run()
assert(stage == 6 and queue:list()[2].status == "done", "retry finished")
assert(saw_progress and ui_ticks >= 4, "UI remained responsive and progress arrived")
assert(library["example:m1"].downloads.c3.path == output .. ".c3", "second archive in library")

local reopened = Queue.new{
    settings = LuaSettings:open(settings_path), library = library,
    sources = { example = source }, download = download, http_factory = function() return {} end,
}
assert(reopened:list()[1].status == "done" and reopened:list()[2].status == "done", "queue survives settings reload")
assert(reopened:list()[4].status == "queued", "stopped chapter resumes after restart")
assert(not reopened.worker and not reopened.tick_scheduled, "idle queue has no worker/timer")
local queued = reopened:list()[3]
assert(reopened:retry(queued.id) and queued.status == "queued", "retry cancelled job")
assert(reopened:cancel(queued.id) and queued.status == "cancelled", "cancel queued job")
table.insert(reopened.items, { id = "failed-example", status = "failed" })
assert(reopened:clearFinished() == 3, "clear removes done and cancelled rows")
assert(#reopened:list() == 2 and reopened:list()[1].status == "queued"
    and reopened:list()[2].status == "failed", "queued and failed jobs remain visible")
assert(library["example:m1"].downloads.c2.path == output .. ".c2",
    "clearing history preserves downloaded manga")

-- A queue saved by an older version may hold "volume" jobs (merging chapters
-- for Kobo's own reader). They are dropped at load; chapter jobs stay.
local old_path = settings_path .. ".oldvolume"
local old_settings = LuaSettings:open(old_path)
old_settings:saveSetting("download_queue", {
    { id = "9", kind = "volume", key = "volume:9", source_id = "example", manga = manga,
      members = { chapters[1] }, status = "queued", done = 0, total = 0 },
    { id = "10", key = "example:m1:c1", source_id = "example", manga = manga,
      chapter = chapters[4], status = "queued", done = 0, total = 0 },
})
old_settings:flush()
local legacy = Queue.new{
    settings = LuaSettings:open(old_path), library = {}, sources = { example = source },
    download = download, http_factory = function() return {} end,
}
assert(#legacy:list() == 1 and legacy:list()[1].chapter.id == "c1", "old volume jobs dropped at load")
os.remove(old_path)

for _, path in ipairs({ settings_path, settings_path .. ".old", settings_path .. ".attempt",
    output .. ".c2", output .. ".c3" }) do os.remove(path) end
print("Queue checks passed: order, dedupe, live UI, checkpoints, failure, retry, persistence, idle")
