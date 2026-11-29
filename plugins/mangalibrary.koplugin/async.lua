-- Non-blocking background jobs: run a function in a forked subprocess and get
-- its (serializable) result back on the UI thread. The UI stays responsive
-- while sources load; jobs can be cancelled when the user navigates away.
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local buffer = require("string.buffer")

local Async = { jobs = {}, seq = 0 }

-- fn() runs in the child. on_done(result) / on_error(message) run in parent.
-- Returns a job handle with :cancel().
function Async.run(fn, on_done, on_error, opts)
    opts = opts or {}
    Async.seq = Async.seq + 1
    local job = { id = Async.seq, cancelled = false, started = os.time() }
    function job.cancel() end
    if opts.sync or os.getenv("MANGA_LIBRARY_SYNC_JOBS") == "1" then
        -- Tests / environments without fork.
        local ok, result = pcall(fn)
        if ok then if on_done then on_done(result) end
        elseif on_error then on_error(tostring(result)) end
        return job
    end
    local pid, fd = ffiutil.runInSubProcess(function(_, write_fd)
        local ok, result = pcall(fn)
        local payload_ok, payload = pcall(buffer.encode, { ok = ok, result = ok and result or tostring(result) })
        if not payload_ok then
            payload = buffer.encode({ ok = false, result = "Could not serialize result: " .. tostring(payload) })
        end
        ffiutil.writeToFD(write_fd, payload, true)
    end, true)
    if not pid then
        if on_error then on_error("Could not start background task") end
        return job
    end
    job.pid, job.fd = pid, fd
    Async.jobs[job.id] = job
    local interval = 0.1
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
        interval = math.min(interval * 1.3, 0.5)
        UIManager:scheduleIn(interval, poll)
    end
    UIManager:scheduleIn(interval, poll)
    function job:cancel()
        if self.cancelled then return end
        self.cancelled = true
        Async.jobs[self.id] = nil
        if self.pid then
            ffiutil.terminateSubProcess(self.pid)
            local fdc = self.fd
            local function reap()
                if ffiutil.isSubProcessDone(self.pid) then
                    if fdc then pcall(ffiutil.readAllFromFD, fdc) end
                else UIManager:scheduleIn(0.5, reap) end
            end
            UIManager:scheduleIn(0.2, reap)
        end
    end
    return job
end

function Async.cancelAll()
    for _, job in pairs(Async.jobs) do job:cancel() end
end

return Async
