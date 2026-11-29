-- Offline tests for self-hosted extension servers: tools/build_extension_repo.py
-- output (built here into a temp dir and served by a fake HTTP client), index
-- parsing, digest checks, update detection, the 12 h / online-only check,
-- library resolution of downloaded catalog sources, preference over bundled
-- copies with fallback, Update all, uninstall, and the Browse badge.
-- Run (see run.py): SDL_VIDEODRIVER=dummy ./luajit -lsetupkoenv tools/manga-tests/extension_repo.lua /path/to/koreader
local root = assert(arg[1], "Pass repository root")
local TMP = "/tmp/mangalibrary-ext-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
local DataStorage = require("datastorage")
local json = require("dkjson")
local sha2 = require("ffi/sha2")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")

local checks = 0
local function check(cond, msg) if not cond then error(msg or "check failed", 2) end checks = checks + 1 end
local function eq(a, b, msg)
    if a ~= b then error((msg or "mismatch") .. ": expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
    checks = checks + 1
end
local function read(path)
    local f = io.open(path, "rb"); if not f then return nil end
    local s = f:read("*a"); f:close(); return s
end
local function write(path, data) local f = assert(io.open(path, "wb")); f:write(data); f:close() end
local function exists(path) return read(path) ~= nil end

-- Build the repository twice: deterministic and idempotent.
local REPO = TMP .. "/repo"
local build = "python3 '" .. root .. "/tools/build_extension_repo.py' "
assert(os.execute(build .. "'" .. REPO .. "' >/dev/null") == 0, "build_extension_repo.py failed")
write(REPO .. "/stale.txt", "old build output")
assert(os.execute(build .. "'" .. TMP .. "/repo2' >/dev/null") == 0, "second build failed")
assert(os.execute(build .. "'" .. REPO .. "' >/dev/null") == 0, "rebuild failed")
check(not exists(REPO .. "/stale.txt"), "rebuild removes stale files")
check(os.execute("diff -r '" .. REPO .. "' '" .. TMP .. "/repo2' >/dev/null") == 0, "builds are byte-identical")
check(exists(REPO .. "/repo.json") and exists(REPO .. "/index.html") and exists(REPO .. "/.nojekyll"), "repo.json, index.html, .nojekyll")
local index = assert(json.decode(read(REPO .. "/index.json")), "index.json is JSON")

-- App with a fake network and synchronous jobs.
local Manga = dofile(root .. "/plugins/mangalibrary.koplugin/main.lua")
local plugin = Manga:new{ ui = { menu = { registerToMainMenu = function() end } } }
local app = plugin.app
local ext = app.extensions
local INSTALL = TMP .. "/installed"
os.execute("mkdir -p " .. INSTALL)
ext.installDir = function() return INSTALL end
app.covers.start = function() end
app.queue._schedule = function() end
local BASE = "https://ext.test/repo/"
local served = {}       -- rel path -> body override
local requests = {}
local http = {}
function http:request(opts)
    requests[#requests + 1] = opts.url
    local rel = opts.url:sub(1, #BASE) == BASE and opts.url:sub(#BASE + 1) or nil
    local body = rel and (served[rel] or read(REPO .. "/" .. rel))
    if not body then error("HTTP 404 " .. opts.url, 0) end
    return body
end
app.http_direct = http
app.job = function(_, fn, on_done, on_error)
    local ok, result = pcall(fn, http)
    if ok then if on_done then on_done(result) end elseif on_error then on_error(tostring(result)) end
end
local online = false
app.isOnline = function() return online end
local prompted = false
app.online = function(_, fn) prompted = true; return fn() end
app:loadSources()
check(#app.source_errors == 0, "clean start: " .. table.concat(app.source_errors, ", "))

-- URL handling --------------------------------------------------------------
local E = getmetatable(ext).__index
eq(E.indexUrl(" me.github.io/repo/ "), "https://me.github.io/repo/index.json", "server root gets index.json")
eq(E.indexUrl("https://x.test/a/index.json"), "https://x.test/a/index.json", "index url kept")
eq(E.indexUrl("http://nas.local:8080"), "http://nas.local:8080/index.json", "LAN server")
eq(E.resolve(BASE .. "index.json", "catalog/a.lua"), BASE .. "catalog/a.lua", "relative file")
eq(E.resolve(BASE .. "index.json", "/x/a.lua"), "https://ext.test/x/a.lua", "root-relative file")
eq(E.resolve(BASE .. "index.json", "https://cdn.test/a.lua"), "https://cdn.test/a.lua", "absolute file")
eq(E.resolve(BASE .. "index.json", "../secret.lua"), nil, "no parent traversal")
eq(E.resolve(BASE .. "index.json", "file:///etc/passwd"), nil, "no other schemes")

-- Index parsing -------------------------------------------------------------
local items, problems = E.parseIndex(index, BASE .. "index.json")
eq(#items, #index, "every built item is valid"); eq(#problems, 0, "no problems")
local by_id = {}
for _, it in ipairs(items) do by_id[it.id] = it end
check(by_id.asurascans and by_id.asurascans.path == "catalog/asurascans.lua" and #by_id.asurascans.deps >= 2, "catalog item with deps")
check(by_id.mangadex and by_id.mangadex.path == "sources/mangadex.lua", "builtin sources are published too")
eq(by_id.asurascans.url, BASE .. "catalog/asurascans.lua", "file resolved against index url")
local wrapped = E.parseIndex({ extensions = { index[1] } }, BASE .. "index.json")
eq(#wrapped, 1, "object form with extensions[]")
local good = index[1]
local function variant(changes)
    local t = {}
    for k, v in pairs(good) do t[k] = v end
    for k, v in pairs(changes) do t[k] = v end
    return t
end
local bad, why = E.parseIndex({ variant({ sha256 = "abc" }), variant({ id = "../x" }), variant({ file = "../x.lua", path = false }),
    variant({ deps = { { path = "../../etc/passwd", sha256 = good.sha256 } } }), variant({}) }, BASE .. "index.json")
eq(#bad, 1, "invalid items rejected, valid kept"); eq(#why, 5, "problems reported: " .. table.concat(why, "; "))
check(not E.parseIndex("nope", BASE), "non-table index rejected")

-- Index metadata matches what the sources really are (Python parser check).
local plugin_dir = root .. "/plugins/mangalibrary.koplugin/"
for _, it in ipairs(index) do
    local src = dofile(plugin_dir .. it.path)
    eq(src.id, it.id, it.path .. " id"); eq(src.version, it.version, it.id .. " version")
    eq(src.name, it.name, it.id .. " name"); eq(src.lang, it.lang, it.id .. " lang")
    eq(sha2.sha256(read(plugin_dir .. it.path)), it.sha256, it.id .. " sha256")
    for _, d in ipairs(it.deps) do eq(sha2.sha256(read(plugin_dir .. d.path)), d.sha256, it.id .. " dep " .. d.path) end
end

-- Servers and the 12 h check -------------------------------------------------
check(ext:addRepo("ext.test/repo/") == BASE .. "index.json", "add server")
check(ext:addRepo(BASE) == BASE .. "index.json" and #ext:repoUrls() == 1, "no duplicates")
check(not ext:addRepo("   "), "empty address rejected")
local started = ext:checkUpdates(function() end)
check(not started and #requests == 0 and not prompted, "offline: no automatic check and no Wi-Fi prompt")
online = true
local got_count
started = ext:checkUpdates(function(err, count, errors, checked)
    check(not err and checked, "check ran: " .. tostring(err)); got_count = count
    check(not errors or #errors == 0, "no index errors: " .. table.concat(errors or {}, ","))
end)
check(started and #requests == 1 and requests[1] == BASE .. "index.json", "one index request")
eq(got_count, 0, "bundled versions equal server versions: no updates")
eq(ext:updateCount(), 0, "updateCount")
check(not ext:checkUpdates(), "second check within 12 h is skipped"); eq(#requests, 1, "no request")
check(ext:checkUpdates(nil, { force = true }) and #requests == 2, "forced check")
local st = ext:repos()[1].status
eq(st.count, #index, "server status count")

-- Update detection ------------------------------------------------------------
local override_version, extra_items = {}, {}
local function republish()
    local list = json.decode(read(REPO .. "/index.json"))
    for _, it in ipairs(list) do
        if served[it.path] then it.sha256 = sha2.sha256(served[it.path]) end
        if override_version[it.id] then it.version = override_version[it.id] end
        for _, d in ipairs(it.deps) do if served[d.path] then d.sha256 = sha2.sha256(served[d.path]) end end
    end
    for _, it in ipairs(extra_items) do list[#list + 1] = it end
    served["index.json"] = json.encode(list)
end
local function serve_version(id, version, mutate)
    for _, it in ipairs(index) do
        if it.id == id and mutate then served[it.path] = mutate(served[it.path] or read(REPO .. "/" .. it.path)) end
    end
    override_version[id] = version
    republish()
end
local function bump(n) return function(code) return (code:gsub('version = 1, nsfw = false', 'version = ' .. n .. ', nsfw = false', 1)) end end
serve_version("asurascans", 5, bump(5))
ext:checkUpdates(nil, { force = true })
eq(ext:updateCount(), 0, "not installed: no update counted")
local function row(id) for _, r in ipairs(ext:list()) do if r.id == id then return r end end end
check(row("asurascans").server_version == 5 and not row("asurascans").installed, "server version visible")
ext:setCatalogEnabled("asurascans", true)
eq(app.sources.asurascans.version, 1, "bundled copy active")
eq(ext:updateCount(), 1, "installed catalog source with newer server version")
check(row("asurascans").has_update and row("asurascans").update_version == 5, "row shows update")
-- Browse badge and screen.
local ok, err = pcall(function() app:showTab("browse"); local s = app:top(); s.tab = 2; s:refresh() end)
check(ok, "browse extensions tab with update: " .. tostring(err))
UIManager:forceRePaint()

-- Digest mismatch: nothing written, bundled stays.
local good_code = served["catalog/asurascans.lua"]
served["catalog/asurascans.lua"] = good_code .. "\n-- tampered\n"
local install_err
ext:install(row("asurascans"), function(e) install_err = e end)
check(install_err and tostring(install_err):find("Checksum mismatch", 1, true), "digest mismatch rejected: " .. tostring(install_err))
check(not exists(INSTALL .. "/catalog/asurascans.lua"), "no file written on mismatch")
eq(app.sources.asurascans.version, 1, "bundled still active")
served["catalog/asurascans.lua"] = good_code

-- Install: plugin layout + libraries; the download wins over the bundled copy.
install_err = "unset"
ext:install(row("asurascans"), function(e) install_err = e end)
eq(install_err, nil, "install ok")
check(exists(INSTALL .. "/catalog/asurascans.lua"), "catalog file installed")
for _, d in ipairs(by_id.asurascans.deps) do check(exists(INSTALL .. "/" .. d.path), "lib installed " .. d.path) end
eq(app.sources.asurascans.version, 5, "downloaded copy (higher version) active")
check(app.sources.asurascans.from_repo, "marked as downloaded")
eq(app.sources.asurascans.mihon.manga_id("/series/overgeared"), "overgeared", "repo copy works with its libraries")
eq(ext:updateCount(), 0, "no update after install")
check(#app.source_errors == 0, "no load errors: " .. table.concat(app.source_errors, ", "))

-- Library resolution falls back to the bundled lib when one is missing.
os.remove(INSTALL .. "/sources/lib/mihon.lua")
app:loadSources()
eq(app.sources.asurascans.version, 5, "missing lib restored from the bundled copy")
check(exists(INSTALL .. "/sources/lib/mihon.lua"), "bundled lib copied")

-- A broken download falls back to the bundled copy.
write(INSTALL .. "/catalog/asurascans.lua", "error('boom')")
app:loadSources()
eq(app.sources.asurascans.version, 1, "bundled fallback when the download fails")
check(#app.source_errors == 1 and app.source_errors[1]:find("boom", 1, true), "load error reported")
write(INSTALL .. "/catalog/asurascans.lua", good_code)
app:loadSources()
eq(app.sources.asurascans.version, 5, "repaired download active again")

-- A downloaded copy that is not newer than the bundled one is ignored.
local wc = {}
for k, v in pairs(by_id.weebcentral) do wc[k] = v end
wc.version = 1
ext:installRepoItem(wc, function(e) check(not e, "older install: " .. tostring(e)) end)
eq(app.sources.weebcentral.origin, "builtin", "bundled builtin (v2) preferred over downloaded v1")
ext:removeDownload("weebcentral"); app:loadSources()

-- Builtin update through a new library version; catalog users of the bundled
-- library are unaffected. Plus a second update for Update all.
served["sources/lib/mangadex_base.lua"] = read(REPO .. "/sources/lib/mangadex_base.lua"):gsub("Base.VERSION = 3", "Base.VERSION = 9", 1)
serve_version("mangadex", 9)
serve_version("mangatown", 4, bump(4))
ext:setCatalogEnabled("mangatown", true)
ext:checkUpdates(nil, { force = true })
eq(ext:updateCount(), 2, "two updates: builtin mangadex and catalog mangatown")
local progress = 0
ext:updateAll(function(errors) check(#errors == 0, "update all: " .. table.concat(errors, ",")) end,
    function() progress = progress + 1 end)
eq(progress, 2, "update all progress")
eq(app.sources.mangadex.version, 9, "builtin replaced by newer download")
eq(app.sources.mangatown.version, 4, "catalog source updated")
eq(ext:updateCount(), 0, "nothing pending")
ext:setCatalogEnabled("mangadex_fr", true)
eq(app.sources.mangadex_fr.version, 3, "bundled catalog source keeps the bundled library")

-- Uninstall a downloaded copy: back to bundled; shared libs stay in use.
ext:uninstall(row("mangadex"), function() end)
eq(app.sources.mangadex.version, 3, "bundled MangaDex after removing the download")
check(not exists(INSTALL .. "/sources/lib/mangadex_base.lua"), "unused library removed")
check(exists(INSTALL .. "/sources/lib/html.lua"), "library still used by another download kept")

-- Old-style single-file extension from a third-party server.
local legacy = [[return { id = "legacytest", name = "Legacy Test", lang = "en", version = 2,
    search = function() return { items = {} } end, chapters = function() return {} end, pages = function() return {} end }]]
served["third/legacy.lua"] = legacy
extra_items[#extra_items + 1] = { id = "legacytest", name = "Legacy Test", lang = "en", version = 2,
    file = "third/legacy.lua", sha256 = sha2.sha256(legacy) }
republish()
ext:checkUpdates(nil, { force = true })
ext:install(row("legacytest"), function(e) check(not e, "legacy install: " .. tostring(e)) end)
check(exists(INSTALL .. "/legacytest.lua") and app.sources.legacytest, "single-file extension installed and loaded")
ext:uninstall(row("legacytest"), function() end)
check(not app.sources.legacytest and not exists(INSTALL .. "/legacytest.lua"), "single-file extension removed")

-- Switching servers.
check(ext:addRepo("https://other.test/ext/"), "second server")
ext:useOnlyRepo("https://other.test/ext/index.json")
eq(#ext:activeRepos(), 1); eq(ext:activeRepos()[1], "https://other.test/ext/index.json", "switched")
ext:setRepoEnabled(BASE .. "index.json", true); eq(#ext:activeRepos(), 2, "re-enabled")
ext:removeRepo("https://other.test/ext/index.json"); eq(#ext:repoUrls(), 1, "removed")
local ok2, err2 = pcall(function() app:open("options", { kind = "repos" }) end)
check(ok2, "servers screen: " .. tostring(err2))
UIManager:forceRePaint()

print("Extension server tests passed: " .. checks .. " checks")
os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua"); os.remove(DataStorage:getSettingsDir() .. "/mangalibrary.lua.old")
os.execute("rm -rf " .. TMP)
