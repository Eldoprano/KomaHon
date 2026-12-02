-- Memory on small readers (a Kobo Clara has 248 MiB and no swap).
--
--  * Memory.log(where): one line in crash.log with the process's resident
--    memory, what the system still has available and the Lua heap.
--  * Memory.free(hard): give memory back: a Lua collection, and with `hard`
--    also KOReader's rendered-page cache, the open document's own cache and
--    the plugin's image caches (Memory.onFree).
--  * Memory.fork(fn, with_pipe, what): ffi/util.runInSubProcess that frees
--    memory first when little is left, and frees everything and tries once
--    more when the fork fails. Every background task is a fork of the whole
--    KOReader process, so this is where a full memory shows first.
--  * Memory.forkFailed / Memory.forkWorked: one message for the reader when
--    background work cannot start, instead of one per task.
local logger = require("logger")

-- One shared copy: several files dofile this module.
if package.loaded["mangalibrary/memory"] then return package.loaded["mangalibrary/memory"] end
local Memory = {
    LOW_MB = 40,            -- below this much available memory: free before forking
    FORK_LOG_SECONDS = 5,   -- a burst of forks (covers) gets one "before fork" line, unless memory is low
    PERIODIC_SECONDS = 240,
    TELL_SECONDS = 300,     -- at most one "not enough memory" message in this time
    hooks = {},
    context = nil,          -- function() -> text added to each line (running tasks)
    tell = nil,             -- function(text): show a message to the reader
    proc = "/proc",         -- tests point this at a folder of their own
}
package.loaded["mangalibrary/memory"] = Memory

local function read(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local text = f:read(4096)
    f:close()
    return text
end

-- { rss, available, total, lua } in kB; rss/available/total are nil where
-- /proc is not there.
function Memory.read()
    local out = { lua = collectgarbage("count") }
    local statm = read(Memory.proc .. "/self/statm")
    local pages = statm and tonumber(statm:match("^%d+%s+(%d+)"))
    if pages then out.rss = pages * 4 end -- 4 KiB pages on every supported device
    local meminfo = read(Memory.proc .. "/meminfo")
    if meminfo then
        out.total = tonumber(meminfo:match("MemTotal:%s*(%d+)"))
        out.available = tonumber(meminfo:match("MemAvailable:%s*(%d+)"))
        if not out.available then
            local free = tonumber(meminfo:match("MemFree:%s*(%d+)"))
            local buffers = tonumber(meminfo:match("Buffers:%s*(%d+)")) or 0
            local cached = tonumber(meminfo:match("\nCached:%s*(%d+)")) or 0
            if free then out.available = math.floor((free + buffers + cached) * 0.8) end
        end
    end
    return out
end

local function mb(kb) return kb and string.format("%.1f", kb / 1024) or "?" end

function Memory.line(where, m)
    m = m or Memory.read()
    local text = string.format("memory [%s]: process %s MB, available %s of %s MB, Lua %s MB",
        tostring(where), mb(m.rss), mb(m.available), m.total and tostring(math.floor(m.total / 1024)) or "?", mb(m.lua))
    if Memory.context then
        local ok, extra = pcall(Memory.context)
        if ok and extra and extra ~= "" then text = text .. ", " .. extra end
    end
    return text
end

function Memory.log(where)
    local m = Memory.read()
    Memory.last = m
    logger.info("mangalibrary: " .. Memory.line(where, m))
    return m
end

-- Is there less than `limit_mb` (default LOW_MB) available? False where
-- the system does not say.
function Memory.low(limit_mb)
    local m = Memory.read()
    return m.available ~= nil and m.available < (limit_mb or Memory.LOW_MB) * 1024
end

-- A function that drops one of the plugin's caches (covers held in memory,
-- decoded pages, chapter lists that are on disk).
function Memory.onFree(name, fn)
    Memory.hooks[name] = fn
end

function Memory.free(hard)
    if hard then
        for name, fn in pairs(Memory.hooks) do
            local ok, err = pcall(fn)
            if not ok then logger.warn("mangalibrary: freeing", name, "failed:", err) end
        end
        -- Rendered pages (tiles) of the open document: redrawn when needed.
        pcall(function() require("document/doccache"):clear() end)
        -- The open document's own store of decoded images (MuPDF).
        pcall(function()
            local ui = require("apps/reader/readerui").instance
            local doc = ui and ui.document and ui.document._document
            if doc and doc.cleanCache then doc:cleanCache() end
        end)
    end
    collectgarbage("collect")
    collectgarbage("collect")
end

local function fork_failed_for_memory(err)
    return tostring(err):lower():find("allocate memory", 1, true) ~= nil
        or tostring(err):find("ENOMEM", 1, true) ~= nil
end

-- runInSubProcess with the memory care described above. Returns what
-- runInSubProcess returns (pid, read fd), or false and the error.
function Memory.fork(fn, with_pipe, what)
    local ffiutil = require("ffi/util")
    what = what or "task"
    local now = os.time()
    local low = Memory.low()
    if low then
        Memory.log("low before fork: " .. what)
        Memory.free(true)
    else
        -- The child copies every page of Lua memory it touches: leave it
        -- no garbage to walk through.
        collectgarbage("collect")
    end
    if low or not Memory.fork_logged or now - Memory.fork_logged >= Memory.FORK_LOG_SECONDS then
        Memory.fork_logged = now
        Memory.log("before fork: " .. what)
    end
    local pid, fd = ffiutil.runInSubProcess(fn, with_pipe)
    if pid then
        Memory.forkWorked()
        return pid, fd
    end
    Memory.log("fork failed: " .. what)
    Memory.free(true)
    local first_error = fd
    pid, fd = ffiutil.runInSubProcess(fn, with_pipe)
    if pid then
        Memory.log("fork worked after freeing memory: " .. what)
        Memory.forkWorked()
        return pid, fd
    end
    Memory.log("fork failed again: " .. what)
    return false, fd or first_error
end

-- Background work could not start. The reader is told once, not once per
-- task; `quiet` only counts it (a retry follows).
function Memory.forkFailed(err, quiet)
    Memory.fork_failures = (Memory.fork_failures or 0) + 1
    if quiet or not Memory.tell then return false end
    local now = os.time()
    if Memory.told and now - Memory.told < Memory.TELL_SECONDS then return false end
    Memory.told = now
    local text
    if fork_failed_for_memory(err) then
        text = "Not enough memory to download or sync right now.\n\n"
            .. "Leave the chapter and try again. If it keeps happening, restart KOReader."
    else
        text = "Background work could not start (" .. tostring(err) .. ").\n\nRestart KOReader if it keeps happening."
    end
    pcall(Memory.tell, text)
    return true
end

function Memory.forkWorked()
    if Memory.fork_failures and Memory.fork_failures > 0 then
        Memory.fork_failures = 0
        Memory.told = nil
    end
end

Memory.isMemoryError = fork_failed_for_memory

-- A line every few minutes while `active()` says the plugin is in use. The
-- timer stops when it is not (an idle KOReader schedules nothing of ours, so
-- it can stay in standby); Memory.wakePeriodic() starts it again.
function Memory.startPeriodic(active)
    if Memory.periodic then return Memory.wakePeriodic() end
    local UIManager = require("ui/uimanager")
    Memory.periodic_active = active
    Memory.periodic = function()
        Memory.periodic_scheduled = false
        local ok, on = pcall(Memory.periodic_active)
        if not (ok and on) then return end
        Memory.log("periodic")
        Memory.periodic_scheduled = true
        UIManager:scheduleIn(Memory.PERIODIC_SECONDS, Memory.periodic)
    end
    Memory.wakePeriodic()
end

-- The plugin is in use again (a screen shown, a chapter or a download started).
function Memory.wakePeriodic()
    if not Memory.periodic or Memory.periodic_scheduled then return end
    Memory.periodic_scheduled = true
    require("ui/uimanager"):scheduleIn(Memory.PERIODIC_SECONDS, Memory.periodic)
end

return Memory
