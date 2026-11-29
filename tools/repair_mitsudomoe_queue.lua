-- One-time N613 repair for the Egg-number ordering bug. Run only on a backed-up
-- settings file, first without --write to inspect and then with --write.
local path = assert(arg[1], "Pass the KOReader mangalibrary.lua settings path")
local write = arg[2] == "--write"
assert(not arg[2] or write, "Only --write is supported")
local Settings = require("luasettings")
local settings = Settings:open(path)
local jobs = assert(settings:readSetting("download_queue"), "No download queue")
local id = "01J76XYAC6BPV0MT86TRD864CC"
local cancelled = {
    ["Egg 248"] = true, ["Egg 247"] = true, ["Egg 238"] = true,
    ["Egg 237"] = true, ["Egg 236"] = true, ["Egg 235"] = true,
    ["Egg 234"] = true,
}
local retained, removed = {}, 0
for _, job in ipairs(jobs) do
    local target = job.source_id == "weebcentral" and job.manga
        and tostring(job.manga.id) == id
    local wrong_chapter = target and job.status == "cancelled" and job.chapter
        and cancelled[job.chapter.title]
    local wrong_volume = target and job.kind == "volume" and job.status == "failed"
        and job.members and #job.members == 10
        and job.members[1].title == "Egg 248"
        and job.members[10].title == "Egg 232"
    if wrong_chapter or wrong_volume then
        removed = removed + 1
        print(string.format("[remove %d] %s %s", removed, job.kind or "chapter",
            job.chapter and job.chapter.title or "Egg 248 to Egg 232"))
        io.stdout:flush()
    else
        retained[#retained + 1] = job
        print(string.format("[retain %d] %s %s", #retained,
            job.status or "unknown", job.chapter and job.chapter.title or "other"))
        io.stdout:flush()
    end
end
assert(removed == 8 and #retained == 3,
    "Unexpected queue state; no changes made")
for _, job in ipairs(retained) do
    assert(job.status == "done" and job.chapter and
        ({ ["Egg 233"] = true, ["Egg 232.5"] = true,
           ["Egg 232"] = true })[job.chapter.title],
        "Unexpected retained job; no changes made")
end
if write then
    settings:saveSetting("download_queue", retained)
    settings:flush()
end
print(write and "Queue repaired; downloaded manga and partial pages untouched"
    or "Dry run only; queue unchanged")
io.stdout:flush()
