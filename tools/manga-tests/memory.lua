-- Memory on small readers: the log line, freeing before a fork, one more
-- try after a fork that failed, and one message when background work
-- cannot start. SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv memory.lua /repo
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-memory-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/proc/self")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local Memory = dofile(root .. "/plugins/mangalibrary.koplugin/memory.lua")
local Async = dofile(root .. "/plugins/mangalibrary.koplugin/async.lua")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end
local function write(path, text) local f = assert(io.open(path, "w")); f:write(text); f:close() end
local function meminfo(available_kb)
    write(tmp .. "/proc/meminfo", "MemTotal:         253952 kB\nMemFree:           5000 kB\nMemAvailable:   "
        .. available_kb .. " kB\nBuffers:            100 kB\nCached:           20000 kB\n")
end

-- The line: process size from statm (pages), what is available, the Lua heap.
Memory.proc = tmp .. "/proc"
write(tmp .. "/proc/self/statm", "40000 25600 3000 100 0 20000 0\n")
meminfo(81920)
local m = Memory.read()
check(m.rss == 25600 * 4 and m.available == 81920 and m.total == 253952 and m.lua > 0, "statm and meminfo are read")
Memory.context = function() return "1 task(s)" end
local line = Memory.line("start", m)
check(line:find("memory [start]: process 100.0 MB, available 80.0 of 248 MB, Lua ", 1, true)
    and line:find(", 1 task(s)", 1, true), "line: " .. line)
check(not Memory.low() and Memory.low(100), "80 MB is not low, but below 100")
meminfo(20480)
check(Memory.low(), "20 MB available is low")
-- A system without MemAvailable (old kernels): free + buffers + cache, less a margin.
write(tmp .. "/proc/meminfo", "MemTotal: 253952 kB\nMemFree: 10000 kB\nBuffers: 1000 kB\nCached: 39000 kB\n")
check(Memory.read().available == 40000, "MemAvailable estimated")
-- No /proc: nothing is known, nothing is low, the line still prints.
Memory.proc = tmp .. "/nowhere"
check(Memory.read().rss == nil and not Memory.low() and Memory.line("x"):find("process ? MB", 1, true), "no /proc")
Memory.proc = tmp .. "/proc"

-- Forks. The real one is replaced: it fails as the Kobo's did.
local real_fork = ffiutil.runInSubProcess
local forks, fail_first = 0, 0
ffiutil.runInSubProcess = function()
    forks = forks + 1
    if forks <= fail_first then return false, "fork failed: Cannot allocate memory" end
    return 4242, 7
end
local freed, hard_frees = {}, 0
Memory.onFree("test cache", function() freed[#freed + 1] = "cache"; hard_frees = hard_frees + 1 end)
local messages = {}
Memory.tell = function(text) messages[#messages + 1] = text end

meminfo(81920)
forks, fail_first = 0, 0
local pid = Memory.fork(function() end, true, "plenty")
check(pid == 4242 and forks == 1 and hard_frees == 0, "enough memory: forks at once, frees nothing")
meminfo(20480)
forks, fail_first = 0, 0
pid = Memory.fork(function() end, true, "low")
check(pid == 4242 and forks == 1 and hard_frees == 1, "little memory: caches are freed before the fork")
meminfo(81920)
forks, fail_first, hard_frees = 0, 1, 0
pid = Memory.fork(function() end, true, "retry")
check(pid == 4242 and forks == 2 and hard_frees == 1, "a failed fork frees the caches and is tried once more")
forks, fail_first, hard_frees = 0, 99, 0
local err
pid, err = Memory.fork(function() end, true, "hopeless")
check(pid == false and forks == 2 and tostring(err):find("Cannot allocate memory", 1, true), "two failures: the error comes back")
check(Memory.isMemoryError(err) and not Memory.isMemoryError("fork failed: Resource temporarily unavailable"),
    "out of memory is told from other failures")

-- One message for the reader, however many tasks fail; again after forks work.
Memory.fork_failures, Memory.told = 0, nil
check(Memory.forkFailed(err, true) == false and #messages == 0, "a failure that is retried says nothing")
check(Memory.forkFailed(err) == true and #messages == 1 and messages[1]:find("Not enough memory", 1, true), "the message")
check(Memory.forkFailed(err) == false and Memory.forkFailed(err) == false and #messages == 1, "said once")
Memory.forkWorked()
check(Memory.fork_failures == 0 and Memory.forkFailed(err) == true and #messages == 2, "after forks worked, a new failure is said again")

-- A background job: retried, then its error starts with Async.START_ERROR
-- and the reader was told once for all of them.
Memory.fork_failures, Memory.told, messages = 0, nil, {}
forks, fail_first = 0, 9999
local errors = {}
for i = 1, 4 do
    Async.run(function() return i end, function() error("must not run") end, function(e) errors[#errors + 1] = e end)
end
local keepalive = require("ui/widget/infomessage"):new{ text = "memory test" }
UIManager:show(keepalive)
local deadline = os.time() + 20
local function wait()
    if #errors == 4 or os.time() > deadline then
        UIManager:close(keepalive)
        return UIManager:quit()
    end
    UIManager:scheduleIn(0.1, wait)
end
UIManager:scheduleIn(0.1, wait)
UIManager:run()
ffiutil.runInSubProcess = real_fork
check(#errors == 4, "every job reports its failure: " .. #errors)
for _, e in ipairs(errors) do check(e:sub(1, #Async.START_ERROR) == Async.START_ERROR, "start error: " .. e) end
check(#messages == 1, "one message for four tasks: " .. #messages)
check(Async.running == 0, "no job slot is left taken")
print("memory: " .. checks .. " checks passed")
