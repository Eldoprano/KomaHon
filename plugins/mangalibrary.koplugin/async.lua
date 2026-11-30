-- Non-blocking background jobs: run a function in a forked subprocess and get
-- its (serializable) result back on the UI thread. The UI stays responsive
-- while sources load; jobs can be cancelled when the user navigates away.
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local buffer = require("string.buffer")
local logger = require("logger")
local Memory = dofile(debug.getinfo(1, "S").source:sub(2):match("(.*/)") .. "memory.lua")

local Async = { jobs = {}, seq = 0 }

-- The last failures, for "Send logs" (each is also written to crash.log,
-- which survives a restart).
-- Shared by every copy of this module (several files dofile it).
Async.recent_errors = package.loaded["mangalibrary.async_errors"] or {}
package.loaded["mangalibrary.async_errors"] = Async.recent_errors
local function record_error(msg)
    msg = tostring(msg)
    logger.warn("mangalibrary: background task failed:", msg:sub(1, 500))
    local list = Async.recent_errors
    list[#list + 1] = { time = os.time(), error = msg:sub(1, 300) }
    if #list > 20 then table.remove(list, 1) end
end

-- At most MAX_RUNNING children at once: every fork copies the page tables
-- of a large KOReader process, and on a 256 MB Kobo too many at once makes
-- fork() fail. Extra jobs wait their turn; a failed fork is retried after
-- memory was freed (memory.lua). Once forks keep failing, waiting does not
-- help: each further job gets one try, and the reader one message for all.
Async.MAX_RUNNING = 2
Async.GIVE_UP_AFTER = 6 -- failed forks in a row
Async.running = 0
Async.waiting = {}
local RETRY_DELAYS = { 0.3, 1, 2.5 }

local function start_next()
    while Async.running < Async.MAX_RUNNING and #Async.waiting > 0 do
        local launch = table.remove(Async.waiting, 1)
        launch()
    end
end

-- How an error starts when the task never ran (screens can tell it from a
-- failure of the task itself; the reader was told already, see memory.lua).
Async.START_ERROR = "Could not start background task"

-- fn() runs in the child. on_done(result) / on_error(message) run in parent.
-- Returns a job handle with :cancel().
function Async.run(fn, on_done, on_error, opts)
    opts = opts or {}
    local caller_on_error = on_error
    on_error = function(msg)
        record_error(msg)
        if caller_on_error then caller_on_error(msg) end
    end
    -- A callback that raises would end KOReader (it runs from a UIManager
    -- task): log it instead. The job slot is free again either way. (Jobs
    -- run inline, in tests, still raise.)
    local function guarded(cb)
        return cb and function(value)
            local ok, err = xpcall(cb, debug.traceback, value)
            if not ok then record_error("callback failed: " .. tostring(err)) end
        end
    end
    local inline = opts.sync or os.getenv("MANGA_LIBRARY_SYNC_JOBS") == "1"
    if not inline then on_done, on_error = guarded(on_done), guarded(on_error) end
    Async.seq = Async.seq + 1
    local job = { id = Async.seq, cancelled = false, started = os.time() }
    function job.cancel(self) self.cancelled = true end
    if inline then
        -- Tests / environments without fork.
        local ok, result = pcall(fn)
        if ok then if on_done then on_done(result) end
        elseif on_error then on_error(tostring(result)) end
        return job
    end
    local slot = false
    local function release()
        if slot then
            slot = false
            Async.running = Async.running - 1
            UIManager:nextTick(start_next)
        end
    end
    local attempt = 0
    local launch
    launch = function()
        if job.cancelled then return end
        slot = true
        Async.running = Async.running + 1
        attempt = attempt + 1
        job.started = os.time()
        local pid, fd = Memory.fork(function(_, write_fd)
            local ok, result = pcall(fn)
            local payload_ok, payload = pcall(buffer.encode, { ok = ok, result = ok and result or tostring(result) })
            if not payload_ok then
                payload = buffer.encode({ ok = false, result = "Could not serialize result: " .. tostring(payload) })
            end
            ffiutil.writeToFD(write_fd, payload, true)
        end, true, opts.name or "background task")
        if not pid then
            release()
            local why = tostring(fd or "unknown error")
            logger.warn("mangalibrary: background task did not start (attempt " .. attempt .. "):", why)
            local delay = RETRY_DELAYS[attempt]
            if (Memory.fork_failures or 0) >= Async.GIVE_UP_AFTER then delay = nil end
            Memory.forkFailed(why, delay ~= nil or job.cancelled)
            if delay and not job.cancelled then
                UIManager:scheduleIn(delay, launch)
            elseif on_error and not job.cancelled then
                on_error(Async.START_ERROR .. " (" .. why .. ")")
            end
            return
        end
        job.pid, job.fd = pid, fd
        Async.jobs[job.id] = job
        local interval = 0.05
        local timeout = opts.timeout or 120
        local function poll()
            if job.cancelled then return end
            local done = ffiutil.isSubProcessDone(pid)
            local readable = fd and ffiutil.getNonBlockingReadSize(fd) ~= 0
            if readable or done then
                local data = readable and ffiutil.readAllFromFD(fd) or nil
                if not readable and fd then ffiutil.readAllFromFD(fd) end
                job.fd = nil
                Async.jobs[job.id] = nil
                release()
                if not done then
                    local function reap()
                        if not ffiutil.isSubProcessDone(pid) then UIManager:scheduleIn(1, reap) end
                    end
                    UIManager:scheduleIn(1, reap)
                end
                local ok, decoded = pcall(buffer.decode, data or "")
                if not ok or type(decoded) ~= "table" then
                    if on_error then on_error("Background task ended without a result") end
                elseif decoded.ok then
                    if on_done then on_done(decoded.result) end
                elseif on_error then on_error(tostring(decoded.result)) end
                return
            end
            if os.time() - job.started > timeout then
                job:cancel()
                if on_error then on_error("Timed out after " .. timeout .. " s") end
                return
            end
            -- Quick jobs (most of them) are picked up within ~0.1 s; long
            -- ones are polled at most twice a second.
            interval = math.min(interval * 1.4, 0.5)
            UIManager:scheduleIn(interval, poll)
        end
        UIManager:scheduleIn(interval, poll)
    end
    function job:cancel()
        if self.cancelled then return end
        self.cancelled = true
        Async.jobs[self.id] = nil
        for i, w in ipairs(Async.waiting) do
            if w == launch then table.remove(Async.waiting, i); break end
        end
        if self.pid then
            ffiutil.terminateSubProcess(self.pid)
            local fdc, cpid = self.fd, self.pid
            self.fd = nil
            local function reap()
                if ffiutil.isSubProcessDone(cpid) then
                    if fdc then pcall(ffiutil.readAllFromFD, fdc) end
                else UIManager:scheduleIn(0.5, reap) end
            end
            UIManager:scheduleIn(0.2, reap)
        end
        release()
    end
    if Async.running < Async.MAX_RUNNING then launch()
    else Async.waiting[#Async.waiting + 1] = launch end
    return job
end

function Async.cancelAll()
    for _, job in pairs(Async.jobs) do job:cancel() end
end

return Async
