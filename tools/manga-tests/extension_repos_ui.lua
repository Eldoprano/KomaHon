-- Browse → Extensions → Extension repos (ui/options.lua KINDS.repos,
-- extensions.lua suwayomiRepos/refreshSuwayomiRepos/addSuwayomiRepo,
-- ui/browse.lua repoRow): the Mihon repos of the Suwayomi server are listed
-- (read with GraphQL, mocked here: never a real server), labelled apart from
-- KomaHon's own servers; adding one adds it to the Suwayomi server; the
-- Browse row counts both; the 18+ switch is on that page. Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)

local TMP = "/tmp/mangalibrary-ext-repos-ui-test"
os.execute("rm -rf " .. TMP .. " && mkdir -p " .. TMP)
G_reader_settings = require("luasettings"):open(TMP .. "/settings.lua")
G_defaults = require("luadefaults"):open()
require("document/canvascontext"):init(require("device"))
require("ui/bidi").setup("en")
local UIManager = require("ui/uimanager")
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
app.extensions.checkUpdates = function() end
local messages, toasts = {}, {}
app.message = function(_, t) messages[#messages + 1] = tostring(t) end
app.toast = function(_, t) toasts[#toasts + 1] = tostring(t) end
local inputs = {}
app.input = function(_, title, _, cb) inputs[#inputs + 1] = { title = title, cb = cb } end

local count = 0
local function check(cond, msg) if not cond then error("FAIL: " .. msg, 2) end count = count + 1 end
local function strings(screen)
    local out = {}
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and type(op.widget.text) == "string" then out[#out + 1] = op.widget.text end
    end
    return table.concat(out, "\n")
end
local function tap(screen, text)
    local at
    for _, op in ipairs(screen.ops) do
        if op.kind == "widget" and op.widget.text == text then at = op end
    end
    assert(at, "no '" .. text .. "' on screen")
    local x, y = at.x + 2, at.y + 2
    for i = #screen.hits, 1, -1 do
        local h = screen.hits[i]
        if x >= h.x and x < h.x + h.w and y >= h.y and y < h.y + h.h and h.tap then return h.tap() end
    end
    error("'" .. text .. "' is not tappable")
end
local function find(screen, text) return strings(screen):find(text, 1, true) ~= nil end
-- Run what the screen scheduled (the first read of the repo list).
local function ticks()
    for _ = 1, 3 do UIManager:_checkTasks() end
end

-- ------------------------------------------------------- no Suwayomi server
local function browse_row()
    app:showTab("browse", { tab = 2 })
    local b = app:top()
    for _, r in ipairs(b:extensionRows()) do if r.title == "Extension repos" then return r, b end end
end
local row = browse_row()
check(row and row.subtitle:find("No Suwayomi server for Mihon repos · 0 KomaHon servers", 1, true),
    "Browse row without Suwayomi: " .. tostring(row and row.subtitle))
app:open("options", { kind = "repos" })
local s = app:top()
check(find(s, "Mihon extension repos (on your Suwayomi server)") and find(s, "KomaHon extension servers"),
    "both sections, labelled")
check(find(s, "Connect a Suwayomi server"), "no server: offer to connect one")
check(find(s, "None added (none is built in)"), "KomaHon servers: none, and none is built in")

-- 18+ switch on the page.
app:setPref("show_nsfw", false)
check(find(s, "Show 18+ sources"), "18+ switch on the repos page")
tap(s, "Show 18+ sources")
check(app:pref("show_nsfw") == true, "18+ switch turns show_nsfw on")
tap(s, "Show 18+ sources")
check(app:pref("show_nsfw") == false, "and off again")
app:pop()

-- ---------------------------------------------------------- mocked server
local server = { stores = { "https://example.org/keiyoushi/index.pb", "https://example.org/yuzono/index.pb" },
    names = { ["https://example.org/keiyoushi/index.pb"] = "Keiyoushi", ["https://example.org/yuzono/index.pb"] = "Yūzōnō" },
    calls = {}, sent = {} }
local http = {}
function http.request(_, req)
    local body = json.decode(req.body or "{}") or {}
    local q, v = body.query or "", body.variables or {}
    server.calls[#server.calls + 1] = q
    check(req.url:find("^http://example%.org:4567/"), "only the configured test server: " .. tostring(req.url))
    if server.down then return { code = 503, headers = {}, body = "down" } end
    local function ok(data) return { code = 200, headers = {}, body = json.encode({ data = data }) } end
    if q:find('__type(name:"Mutation")', 1, true) then
        return ok({ __type = { fields = { { name = "addExtensionStore" }, { name = "fetchMangaAndChapters" } } } })
    elseif q:find("extensionStores{", 1, true) then
        local nodes = {}
        for _, u in ipairs(server.stores) do nodes[#nodes + 1] = { indexUrl = u, name = server.names[u], isLegacy = false } end
        return ok({ extensionStores = { nodes = nodes } })
    elseif q:find("addExtensionStore", 1, true) then
        server.sent[#server.sent + 1] = v.u
        local stored = v.u:gsub("index%.min%.json$", "index.pb")
        server.stores[#server.stores + 1] = stored
        server.names[stored] = "Cursed"
        return ok({ addExtensionStore = { extensionStore = { indexUrl = stored, name = "Cursed" } } })
    elseif q:find("fetchExtensions", 1, true) then
        return ok({ fetchExtensions = { extensions = { { pkgName = "eu.kanade.tachiyomi.extension.en.cursed",
            name = "Cursed One", lang = "en", versionName = "1.4.1", versionCodeLong = 1, isInstalled = false,
            hasUpdate = false, isObsolete = false, contentWarning = "SAFE", iconUrl = "/i",
            storeIndexUrl = "https://example.org/cursed/index.pb" } } } })
    elseif q:find("sources{", 1, true) then
        return ok({ sources = { nodes = {} } })
    end
    error("Unexpected GraphQL request: " .. q)
end
app.http_direct = http
app.settings:saveSetting("suwayomi", { url = "http://example.org:4567" })

-- Before the first read: guessed from the extensions' repo field.
app.extensions:storeSuwayomiExtensions({ { pkgName = "a", name = "A", lang = "en", installed = true,
    repo = "https://example.org/keiyoushi/index.pb" } })
local list, known = app.extensions:suwayomiRepos()
check(#list == 1 and not known, "unknown list guessed from extensions")

app:open("options", { kind = "repos" })
s = app:top()
check(s.mihon_state == "loading", "repo list read when the page opens (already online)")
ticks()
check(s.mihon_state == "done", "read done")
check(find(s, "Keiyoushi") and find(s, "Yūzōnō") and find(s, "https://example.org/keiyoushi/index.pb"),
    "Suwayomi repos listed with names and URLs")
check(not find(s, "Connect a Suwayomi server"), "no connect offer when connected")
check(#(app.settings:readSetting("suwayomi_repos") or {}) == 2, "list kept for offline use")
local reads = 0
for _, q in ipairs(server.calls) do if q:find("extensionStores{", 1, true) then reads = reads + 1 end end
s:refresh(); s:refresh()
local reads2 = 0
for _, q in ipairs(server.calls) do if q:find("extensionStores{", 1, true) then reads2 = reads2 + 1 end end
check(reads2 == reads, "redraws do not ask the server again")

-- Add a Mihon repo: goes to the Suwayomi server.
tap(s, "Add Mihon repo")
check(#inputs == 1 and inputs[1].title:find("Mihon", 1, true), "asks for the repo URL")
inputs[1].cb("https://example.org/cursed/index.min.json")
check(server.sent[1] == "https://example.org/cursed/index.min.json", "addExtensionStore sent to Suwayomi")
check(find(s, "Cursed") and #(app.settings:readSetting("suwayomi_repos")) == 3, "new repo listed")
check(toasts[#toasts] and toasts[#toasts]:find("Repo added", 1, true), "told it was added")
local exts = app.extensions:suwayomiExtensions()
check(#exts == 1 and exts[1].name == "Cursed One", "extensions reloaded from the server")
-- Same repo again (other URL form): nothing sent.
tap(s, "Add Mihon repo")
inputs[2].cb("https://example.org/cursed/repo.json")
check(#server.sent == 1 and toasts[#toasts]:find("already has", 1, true), "already there: nothing sent")
-- Not https.
tap(s, "Add Mihon repo")
inputs[3].cb("http://example.org/x/index.min.json")
check(#server.sent == 1 and messages[#messages]:find("https://", 1, true), "plain http refused")
-- Server down: reload shows the error, the list stays.
server.down = true
tap(s, "Reload from server")
check(s.mihon_state == "error" and find(s, "Could not load") and find(s, "Keiyoushi"), "error shown, list kept")
server.down = false
app:pop()

-- Browse row counts both kinds.
check(app.extensions:addRepo("https://example.org/komahon/"), "a KomaHon server")
row = browse_row()
check(row.subtitle:find("^3 Mihon repos · 1 KomaHon server"), "Browse row: " .. row.subtitle)
app.extensions:setRepoEnabled("https://example.org/komahon/index.json", false)
row = browse_row()
check(row.subtitle:find("^3 Mihon repos · 0 KomaHon servers %(1 off%)"), "Browse row, server off: " .. row.subtitle)

-- Disconnect forgets the list.
app:open("options", { kind = "suwayomi" })
tap(app:top(), "Disconnect")
check(app.settings:readSetting("suwayomi_repos") == nil, "disconnect drops the repo list")

print("Extension repos page checks passed: " .. count)
os.exit(0)
