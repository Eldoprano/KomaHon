-- Test helper: the plugin with real KOReader widgets, empty settings and no
-- network.
--   local H = dofile(root .. "/tools/manga-tests/harness.lua")(root, "name")
--   H.app, H.check(cond, message), H.strings(screen), H.tap(screen, "Label")
-- Jobs run inline (MANGA_LIBRARY_SYNC_JOBS); `app.online` runs its function
-- at once unless the test replaces it.
return function(root, name)
    local ffi = require("ffi")
    ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
    ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)

    local TMP = "/tmp/mangalibrary-" .. name .. "-test"
    os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
    G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
    G_defaults = require("luadefaults"):open()
    require("document/canvascontext"):init(require("device"))
    require("ui/bidi").setup("en")
    local DataStorage = require("datastorage")
    local dir = DataStorage:getSettingsDir()
    os.remove(dir .. "/mangalibrary.lua"); os.remove(dir .. "/mangalibrary.lua.old")
    os.execute("rm -rf '" .. dir .. "/mangalibrary-chapters'")
    os.execute("rm -rf '" .. dir .. "/mangalibrary-library'")
    local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
    local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
    local app = plugin.app
    app.covers.start = function() end
    app.queue._schedule = function() end
    app.extensions.checkUpdates = function() end
    app.extensions.loadList = function(_, cb) if cb then cb("no network in this test") end end
    app.online = function(_, fn) return fn() end

    local H = { app = app, tmp = TMP, count = 0 }
    function H.check(cond, message)
        if not cond then error("FAIL: " .. message, 2) end
        H.count = H.count + 1
    end
    --- Every text drawn on `screen`, one per line.
    function H.strings(screen)
        local out = {}
        for _, op in ipairs(screen.ops) do
            if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
        end
        return table.concat(out, "\n")
    end
    --- What a tap at x, y does (the last hit wins); nil when nothing is there.
    function H.hitAt(screen, x, y)
        for i = #screen.hits, 1, -1 do
            local h = screen.hits[i]
            if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + h.h and h.tap then return h end
        end
    end
    --- Taps the drawn label `text` like a finger would.
    function H.tap(screen, text)
        local at
        for _, op in ipairs(screen.ops) do
            if op.kind == "widget" and op.widget.text == text then at = op end
        end
        assert(at, "no '" .. text .. "' on screen")
        local hit = H.hitAt(screen, at.x + 2, at.y + 2)
        if not hit then error("'" .. text .. "' is not tappable") end
        return hit.tap()
    end
    --- Runs what UIManager has scheduled and is due (the tick after a tap).
    -- `action`: that scheduled function is made due first (a timer).
    function H.pump(action)
        local UIManager = require("ui/uimanager")
        if action then
            UIManager:unschedule(action)
            UIManager:scheduleIn(0, action)
        end
        UIManager._now = require("ui/time").now()
        UIManager:_checkTasks()
    end
    --- True while `action` is still scheduled.
    function H.scheduled(action)
        for _, task in ipairs(require("ui/uimanager")._task_queue) do
            if task.action == action then return true end
        end
        return false
    end
    return H
end
