-- Tracker updates after reading run one at a time, send only what is
-- needed, and do not undo a login or a link changed while they ran.
local root = assert(arg[1], "Pass repository root")
local tmp = "/tmp/mangalibrary-trackerqueue-test"
os.execute("rm -rf " .. tmp .. " && mkdir -p " .. tmp .. "/Manga")
G_reader_settings = require("luasettings"):open(tmp .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
local DataStorage = require("datastorage")
local sdir = DataStorage:getSettingsDir()
os.remove(sdir .. "/mangalibrary.lua"); os.remove(sdir .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. sdir .. "/mangalibrary-chapters' '" .. sdir .. "/mangalibrary-library'")
local buffer = require("string.buffer")
local App = dofile(root .. "/plugins/mangalibrary.koplugin/app.lua")
local app = App.get()
app.settings:saveSetting("download_dir", tmp .. "/Manga")
local checks = 0
local function check(cond, msg) assert(cond, msg); checks = checks + 1 end

app.settings:saveSetting("trackers", { anilist = { token = "test-token-1" } })
local function add(id, progress)
    local entry = app:entry("mangadex", { id = id, title = id })
    app:setFavorite(entry, true)
    entry.chapters = {}
    for i = 1, 20 do entry.chapters[i] = { id = "c" .. i, number = i } end
    entry.read = {}
    entry.trackers = { anilist = { remote_id = 1, progress = progress } }
    return entry
end
local a, b = add("a", 10), add("b", 3)

-- Jobs are captured instead of run; a test finishes them by hand.
local jobs = {}
app.job = function(_, fn, on_done, on_error)
    jobs[#jobs + 1] = { fn = fn, done = on_done, fail = on_error }
    return {}
end
-- What the forked job would send back: the links with the new progress and
-- the logins as the job left them.
local function result(entry, progress, creds)
    local links = buffer.decode(buffer.encode(entry.trackers))
    links.anilist.progress = progress
    return { results = { anilist = { updated = true } }, links = links,
        creds = creds or buffer.decode(buffer.encode(app.settings:readSetting("trackers"))) }
end

-- Marking chapters 11 and 12 read one after the other (the Updates tab does
-- that) and a chapter of another manga: one job, the rest waits.
app:updateTrackers(a, 11)
app:updateTrackers(a, 12)
app:updateTrackers(b, 4)
check(#jobs == 1, "one tracker update runs at a time, started " .. #jobs)
jobs[1].done(result(a, 11))
check(a.trackers.anilist.progress == 11, "the first update is applied")
check(#jobs == 2, "then the next one starts")
jobs[2].done(result(a, 12))
check(a.trackers.anilist.progress == 12, "the same manga goes on to the highest chapter")
check(#jobs == 3, "then the other manga")
jobs[3].done(result(b, 4))
check(b.trackers.anilist.progress == 4 and #jobs == 3 and not app.tracker_busy, "and then it is idle")

-- Several marks while one update runs collapse into one job for the highest.
jobs = {}
app:updateTrackers(a, 13)
app:updateTrackers(a, 14); app:updateTrackers(a, 16); app:updateTrackers(a, 15)
jobs[1].done(result(a, 13))
check(#jobs == 2, "waiting marks of one manga become one update")
jobs[2].done(result(a, 16))
check(#jobs == 2 and a.trackers.anilist.progress == 16, "for the highest chapter")

-- Nothing to send: no background job at all.
jobs = {}
app:updateTrackers(a, 16); app:updateTrackers(a, 5); app:updateTrackers(a, 0)
check(#jobs == 0, "a chapter the tracker already has starts no job")
app.settings:saveSetting("trackers", { anilist = { expires = 1 } }) -- login expired and cleared
app:updateTrackers(a, 17)
check(#jobs == 0, "nor does a tracker that is logged out")
local bare = app:entry("mangadex", { id = "bare", title = "bare" })
app:updateTrackers(bare, 3)
check(#jobs == 0 and not app.tracker_busy, "nor a manga without trackers")

-- A failed job does not block the ones behind it.
app.settings:saveSetting("trackers", { anilist = { token = "test-token-1" } })
jobs = {}
app:updateTrackers(a, 17); app:updateTrackers(b, 5)
jobs[1].fail("Timed out after 120 s")
check(#jobs == 2, "after a failure the next update still runs")
jobs[2].done(result(b, 5))

-- A login renewed by the job is stored...
jobs = {}
app:updateTrackers(a, 18)
jobs[1].done(result(a, 18, { anilist = { token = "test-token-2" } }))
check(app.settings:readSetting("trackers").anilist.token == "test-token-2", "a renewed login is stored")
-- ...but a job that started with the old login does not put it back over a
-- new one, and does not bring back a tracker the reader logged out of.
jobs = {}
app:updateTrackers(a, 19)
app.settings:saveSetting("trackers", { anilist = { token = "test-token-3" } })
jobs[1].done(result(a, 19, { anilist = { expires = 1 } }))
check(app.settings:readSetting("trackers").anilist.token == "test-token-3", "a login made during the update is kept")
jobs = {}
app:updateTrackers(a, 20)
app.settings:saveSetting("trackers", {})
jobs[1].done(result(a, 20, { anilist = { token = "test-token-4" } }))
check(app.settings:readSetting("trackers").anilist == nil, "a logout during the update stays a logout")

-- A link removed while the update ran stays removed.
app.settings:saveSetting("trackers", { anilist = { token = "test-token-1" } })
jobs = {}
b.trackers.anilist.progress = 5
app:updateTrackers(b, 6)
local r = result(b, 6)
b.trackers.anilist = nil
jobs[1].done(r)
check(b.trackers.anilist == nil, "a tracker unlinked during the update is not linked again")

os.execute("rm -rf " .. tmp)
print("trackers_queue: " .. checks .. " checks passed")
