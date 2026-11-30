-- An error inside a background job's callback is logged, not raised into
-- KOReader's main loop (which would end the program).
local root = assert(arg[1], "Pass repository root")
G_reader_settings = require("luasettings"):open("/tmp/mangalibrary-async-guard-test.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local buffer = require("string.buffer")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end

-- Stand-ins for the forked child: it "finishes" at once with `payload`.
local payload
local tasks = {}
UIManager.scheduleIn = function(_, _, fn) tasks[#tasks + 1] = fn end
UIManager.nextTick = function(_, fn) tasks[#tasks + 1] = fn end
local function pump()
    local n = 0
    while #tasks > 0 and n < 100 do
        n = n + 1
        table.remove(tasks, 1)()
    end
end
ffiutil.runInSubProcess = function() return 4242, 7 end
ffiutil.isSubProcessDone = function() return true end
ffiutil.getNonBlockingReadSize = function() return 1 end
ffiutil.readAllFromFD = function() return payload end
ffiutil.terminateSubProcess = function() end

local Async = dofile(root .. "/plugins/mangalibrary.koplugin/async.lua")
for i = #Async.recent_errors, 1, -1 do Async.recent_errors[i] = nil end

-- A normal job.
payload = buffer.encode({ ok = true, result = 5 })
local got
Async.run(function() return 5 end, function(v) got = v end)
pump()
check(got == 5 and Async.running == 0, "a job's result arrives and its slot is free")

-- on_done raises.
local ok = pcall(function()
    Async.run(function() return 5 end, function() error("boom in on_done") end, function() error("not called") end)
    pump()
end)
check(ok, "an error in on_done does not reach the main loop")
check(Async.running == 0, "the slot is free again")
check(#Async.recent_errors == 1 and Async.recent_errors[1].error:find("boom in on_done", 1, true),
    "and it is kept for Send logs")

-- on_error raises.
payload = buffer.encode({ ok = false, result = "HTTP 500 from example.org" })
ok = pcall(function()
    Async.run(function() end, nil, function() error("boom in on_error") end)
    pump()
end)
check(ok and Async.running == 0, "an error in on_error does not reach the main loop either")
local seen = false
for _, e in ipairs(Async.recent_errors) do if e.error:find("boom in on_error", 1, true) then seen = true end end
check(seen, "it is logged too")

-- Jobs after a failed callback still run.
payload = buffer.encode({ ok = true, result = "next" })
got = nil
Async.run(function() end, function(v) got = v end)
pump()
check(got == "next", "later jobs are not affected")

-- Inline jobs (tests) still raise, so a test sees its failure.
ok = pcall(Async.run, function() return 1 end, function() error("visible") end, nil, { sync = true })
check(not ok, "an inline job's callback error is raised")

print("async_guard: " .. checks .. " checks passed")
