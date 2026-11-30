-- Restoring a Mihon backup offers its extension repos to the Suwayomi
-- server (ui/backup.lua offerRepos, suwayomi.lua repoBase/missingRepos/
-- addMissingRepos). GraphQL is mocked: never a real server. Checks the
-- exact repo list sent (existing kept in order + only missing, no duplicates
-- across URL forms), Skip, the KomaHon server (nothing offered), no server,
-- network errors. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)

local TMP = "/tmp/mangalibrary-backup-repos-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local DataStorage = require("datastorage")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-chapters'")
os.execute("rm -rf '" .. DataStorage:getSettingsDir() .. "/mangalibrary-library'")
local json = require("dkjson")
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
app.covers.start = function() end
app.queue._schedule = function() end
app.downloadDir = function() return TMP .. "/downloads" end
app.message = function() end
local Suwayomi = dofile(app.HERE .. "suwayomi.lua")
local Backup = dofile(app.HERE .. "backup.lua")
local PB = Backup.PB

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end
local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end
local function same(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end

-- ------------------------------------------------------- URL matching
local K = "raw.githubusercontent.com/keiyoushi/extensions/repo"
for _, u in ipairs({
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json",       -- Mihon legacy store
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json", -- old Mihon / legacy Suwayomi
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb",       -- modern Suwayomi
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/",
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo",
    "HTTPS://Raw.GitHubUserContent.com/keiyoushi/extensions/repo/index.json",
    "https://github.com/keiyoushi/extensions/tree/repo",
    " https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json?x=1 ",
}) do
    check(Suwayomi.repoBase(u) == K, "same repo base: " .. u .. " -> " .. tostring(Suwayomi.repoBase(u)))
end
check(Suwayomi.repoBase("https://raw.githubusercontent.com/other/extensions/repo/repo.json") ~= K, "other repo differs")
check(Suwayomi.repoBase("https://a.example/repo/sub/repo.json") == "a.example/repo/sub", "only the index file is dropped")
check(Suwayomi.repoBase("not a url") == nil and Suwayomi.repoBase(nil) == nil, "non-URLs")

local missing, skipped = Suwayomi.missingRepos(
    { "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb" },
    { { url = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json", name = "Keiyoushi" },
      { url = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json", name = "Keiyoushi again" },
      { url = "https://a.example/repo/repo.json", name = "A" },
      { url = "https://a.example/repo/index.min.json", name = "A twice" },
      { url = "http://insecure.example/repo.json", name = "Plain" } })
check(#missing == 1 and missing[1].url == "https://a.example/repo/repo.json" and missing[1].name == "A",
    "only the missing repo, once")
check(#skipped == 1 and skipped[1].name == "Plain", "non-https repo skipped")

-- ----------------------------------------------------- GraphQL mock server
local function server(opts)
    local s = { stores = opts.stores, calls = {}, legacy = opts.legacy, sent = {} }
    local http = {}
    function http.request(_, req)
        local body = json.decode(req.body or "{}") or {}
        local q, v = body.query or "", body.variables or {}
        s.calls[#s.calls + 1] = q
        if opts.fail then return { code = 503, headers = {}, body = "down" } end
        local function ok(data) return { code = 200, headers = {}, body = json.encode({ data = data }) } end
        if q:find('__type(name:"Mutation")', 1, true) then
            local fields = s.legacy and { { name = "fetchManga" }, { name = "fetchChapters" }, { name = "setSettings" } }
                or { { name = "addExtensionStore" }, { name = "fetchMangaAndChapters" } }
            return ok({ __type = { fields = fields } })
        elseif q:find("extensionStores{", 1, true) then
            local nodes = {}
            for _, u in ipairs(s.stores) do nodes[#nodes + 1] = { indexUrl = u, name = "S", isLegacy = false } end
            return ok({ extensionStores = { nodes = nodes } })
        elseif q:find("addExtensionStore", 1, true) then
            s.sent[#s.sent + 1] = v.u
            if opts.reject and v.u:find(opts.reject, 1, true) then
                return { code = 200, headers = {}, body = json.encode({ errors = { { message = "Invalid store" } } }) }
            end
            local stored = v.u:gsub("index%.min%.json$", "index.pb")
            s.stores[#s.stores + 1] = stored
            return ok({ addExtensionStore = { extensionStore = { indexUrl = stored, name = "S" } } })
        elseif q:find("setSettings", 1, true) then
            s.sent[#s.sent + 1] = v.r
            s.stores = v.r
            return ok({ setSettings = { settings = { extensionRepos = v.r } } })
        elseif q:find("settings{extensionRepos}", 1, true) then
            return ok({ settings = { extensionRepos = s.stores } })
        elseif q:find("fetchExtensions", 1, true) then
            s.fetched = true
            return ok({ fetchExtensions = { extensions = { { pkgName = "eu.kanade.tachiyomi.extension.en.comix",
                name = "Comix", lang = "en", versionName = "1.4.1", versionCode = 1, isInstalled = false,
                hasUpdate = false, isObsolete = false, contentWarning = "NSFW", isNsfw = true, iconUrl = "/i", repo = "r" } } } })
        elseif q:find("sources{", 1, true) then
            return ok({ sources = { nodes = {} } })
        elseif q:find("removeExtensionStore", 1, true) then
            s.removed = true
            return ok({ removeExtensionStore = { extensionStore = { indexUrl = v.u } } })
        end
        error("Unexpected GraphQL request: " .. q)
    end
    app.http_direct = http
    return s
end
local function count_calls(s, needle)
    local n = 0
    for _, q in ipairs(s.calls) do if q:find(needle, 1, true) then n = n + 1 end end
    return n
end

-- A Mihon backup with one manga and its extension stores.
local backup_n = 0
local function write_backup(stores)
    backup_n = backup_n + 1
    local spec = { backupManga = { { source = 1234567890123, url = "/title/" .. backup_n, title = "Restored " .. backup_n,
        favorite = true } } }
    local recs = {}
    for _, st in ipairs(stores) do
        recs[#recs + 1] = { indexUrl = st[1], name = st[2], contactWebsite = "https://example.org", signingKey = "ab" }
    end
    spec[PB.UNKNOWN] = Backup.preferenceRecords({ extension_stores = recs })
    local path = TMP .. "/b" .. backup_n .. ".tachibk"
    Backup.write(path, spec)
    return path
end
local STORES = {
    { "https://raw.githubusercontent.com/keiyoushi/extensions/repo/repo.json", "Keiyoushi" }, -- on the server as index.pb
    { "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json", "Keiyoushi (old)" },
    { "https://a.example/ext/repo.json", "Repo A" },
    { "https://b.example/ext/index.min.json", "Repo B" },
    { "https://b.example/ext/", "Repo B again" },
}
local CFG = { url = "http://suwayomi.test:4567", auth_mode = "none" }
-- With a Suwayomi server the unknown Mihon source maps to suwayomi:<id>.
local function restored(n)
    return app.library["suwayomi:1234567890123:/title/" .. n] or app.library["mihon:1234567890123:/title/" .. n]
end
local function restore(path)
    local bs = app:open("backup", { mode = "restore" })
    bs:restore(path)
    return bs
end

-- ---------------------------------------------- modern server, Add
app.settings:saveSetting("suwayomi", CFG)
local s = server({ stores = { "https://existing.example/x/index.pb",
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb" } })
local bs = restore(write_backup(STORES))
check(restored(1), "library restored before the repo question")
check(bs.repo_prompt and not bs.done, "restore asks about the repos")
local text = strings(bs)
check(text:find("Add 2 extension repos from the backup to your Suwayomi server?", 1, true), "question with the count")
check(text:find("Repo A (a.example/ext)", 1, true) and text:find("Repo B (b.example/ext)", 1, true), "names and hosts listed")
check(not text:find("Keiyoushi", 1, true) and not text:find("Repo B again", 1, true), "present and duplicate repos not offered")
check(text:find("Skip", 1, true) and text:find("Add", 1, true), "Skip and Add buttons")
check(#s.sent == 0, "nothing sent before Add")
bs:addRepos()
check(same(s.sent, { "https://a.example/ext/repo.json", "https://b.example/ext/index.min.json" }),
    "addExtensionStore for exactly the missing repos: " .. json.encode(s.sent))
check(not s.removed and count_calls(s, "setSettings") == 0, "nothing removed or replaced")
check(s.stores[1] == "https://existing.example/x/index.pb" and #s.stores == 4, "existing repos stay first, in order")
check(s.fetched, "fetchExtensions after adding")
check(bs.done and not bs.repo_prompt and table.concat(bs.log, "\n"):find("Added 2 extension repos", 1, true), "report")
local listed = false
for _, e in ipairs(app.extensions:suwayomiExtensions()) do
    if e.name == "Comix" then listed = true end
end
check(listed, "the new repo's extensions are stored for Browse → Extensions")
app:pop()

-- Restoring the same backup again: nothing missing, no question.
bs = restore(write_backup(STORES))
check(bs.done and not bs.repo_prompt and table.concat(bs.log, "\n"):find("already has", 1, true), "second restore: nothing to add")
app:pop()

-- Fallback when the server refuses the backup's URL form.
s = server({ stores = {}, reject = "/repo.json" })
bs = restore(write_backup({ { "https://c.example/ext/repo.json", "Repo C" } }))
bs:addRepos()
check(same(s.sent, { "https://c.example/ext/repo.json", "https://c.example/ext/index.min.json" }), "retried as index.min.json")
check(table.concat(bs.log, "\n"):find("Added 1 extension repo", 1, true), "fallback added")
app:pop()

-- Skip.
s = server({ stores = {} })
bs = restore(write_backup(STORES))
check(bs.repo_prompt and #bs.repo_prompt.missing == 3, "fresh server: Keiyoushi, A and B offered once each")
bs:skipRepos()
check(#s.sent == 0 and count_calls(s, "fetchExtensions") == 0 and bs.done, "Skip sends nothing")
check(table.concat(bs.log, "\n"):find("not added", 1, true), "Skip reported")
app:pop()

-- ---------------------------------------------- legacy server (setSettings)
s = server({ legacy = true, stores = { "https://existing.example/x/index.min.json",
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json" } })
bs = restore(write_backup(STORES))
check(bs.repo_prompt and #bs.repo_prompt.missing == 2, "legacy: 2 missing")
bs:addRepos()
check(#s.sent == 1 and same(s.sent[1], {
    "https://existing.example/x/index.min.json",
    "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json",
    "https://a.example/ext/index.min.json",
    "https://b.example/ext/index.min.json" }), "one setSettings: existing in order + missing: " .. json.encode(s.sent))
check(s.fetched and bs.done, "legacy: fetchExtensions after")
app:pop()

-- ---------------------------------------------- errors and no server
s = server({ stores = {}, fail = true })
bs = restore(write_backup(STORES))
check(bs.done and not bs.repo_prompt, "network error: restore finishes")
check(table.concat(bs.log, "\n"):find("Could not check", 1, true), "network error reported")
check(restored(backup_n), "library still restored")
app:pop()

-- Error while adding.
s = server({ stores = {} })
bs = restore(write_backup({ { "https://d.example/ext/repo.json", "Repo D" } }))
server({ stores = {}, fail = true })
bs:addRepos()
check(bs.done and table.concat(bs.log, "\n"):find("Could not add", 1, true), "error while adding reported")
app:pop()

app.settings:delSetting("suwayomi")
s = server({ stores = {} })
bs = restore(write_backup(STORES))
-- No own server: the KomaHon server is in use, and nothing is added to it.
check(app:suwayomiShared(), "the KomaHon server is in use")
check(#s.calls == 0, "KomaHon server: no requests")
check(bs.done and not bs.repo_prompt
    and table.concat(bs.log, "\n"):find("The KomaHon server picks its extension repositories", 1, true),
    "KomaHon server: repos are not offered, one plain line instead")
app:pop()
-- A build without a default server.
ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", "none", 1)
check(app:suwayomiConfig() == nil, "no server at all")
bs = restore(write_backup(STORES))
check(#s.calls == 0, "no Suwayomi server: no requests")
check(bs.done and table.concat(bs.log, "\n"):find("restore again after connecting one", 1, true), "no server: mentioned in the summary")
app:pop()
ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", "https://komahon.example.org", 1)

-- A backup without repos: no extra lines.
app.settings:saveSetting("suwayomi", CFG)
s = server({ stores = {} })
bs = restore(write_backup({}))
check(#s.calls == 0 and bs.done and not table.concat(bs.log, "\n"):find("extension repo", 1, true), "no repos in the backup: nothing asked")
app:pop()

print("backup repo checks passed: " .. count)
