-- Browse → Extensions and its "Extension repos" page (ui/browse.lua,
-- ui/options.lua KINDS.repos and KINDS.suwayomi, extensions.lua), against a
-- mocked GraphQL server (never a real one):
--   * on the KomaHon server (the default, shared by everybody): repos are
--     listed but cannot be added, extensions can be installed and updated
--     but not removed, nothing carries a login, and a refusal (HTTP 403 with
--     a reason) is shown as the server wrote it;
--   * "Check for updates" lets the server update its extensions;
--   * on the reader's own server: repos can be added, extensions removed,
--     and "Use the KomaHon server" goes back to the default.
-- Run via run.py.
local root = assert(arg[1], "Pass repository root")
local ffi = require("ffi")
ffi.cdef[[int setenv(const char *name, const char *value, int overwrite);]]
ffi.C.setenv("MANGA_LIBRARY_SYNC_JOBS", "1", 1)
ffi.C.setenv("MANGA_LIBRARY_OFFLINE_OK", "1", 1)
local SHARED = "https://komahon.example.org"
ffi.C.setenv("MANGA_LIBRARY_SUWAYOMI_URL", SHARED, 1)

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
local messages, toasts = {}, {}
app.message = function(_, t) messages[#messages + 1] = tostring(t) end
app.toast = function(_, t) toasts[#toasts + 1] = tostring(t) end
local inputs = {}
app.input = function(_, title, _, cb) inputs[#inputs + 1] = { title = title, cb = cb } end
local confirms = {}
app.confirm = function(_, text, _, ok_cb) confirms[#confirms + 1] = tostring(text); ok_cb() end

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


-- ---------------------------------------------------------- mocked server
local KEI = "https://example.org/keiyoushi/index.pb"
local function ext(pkg, name, installed, has_update)
    return { pkgName = pkg, name = name, lang = "en", versionName = "1.4.1", versionCodeLong = 1, isInstalled = installed,
        hasUpdate = has_update or false, isObsolete = false, contentWarning = "SAFE", iconUrl = "/i", storeIndexUrl = KEI }
end
local server
local function reset_server(base)
    server = { base = base, stores = { KEI, "https://example.org/yuzono/index.pb" },
        names = { [KEI] = "Keiyoushi", ["https://example.org/yuzono/index.pb"] = "Yūzōnō" },
        exts = { ext("ext.en.alpha", "Alpha", true, true), ext("ext.en.beta", "Beta", true), ext("ext.en.gamma", "Gamma", false) },
        calls = {}, sent = {}, patches = {}, auth = {} }
end
local function ext_by(pkg) for _, e in ipairs(server.exts) do if e.pkgName == pkg then return e end end end
local http = {}
function http.request(_, req)
    local body = json.decode(req.body or "{}") or {}
    local q, v = body.query or "", body.variables or {}
    server.calls[#server.calls + 1] = q
    check(req.url:sub(1, #server.base + 1) == server.base .. "/", "only the server in use: " .. tostring(req.url))
    server.auth[#server.auth + 1] = req.headers and (req.headers.Authorization or req.headers.authorization) or false
    if server.down then return { code = 503, headers = {}, body = "down" } end
    if server.refuse and q:find(server.refuse, 1, true) then
        return { code = 403, headers = {}, body = json.encode({ errors = { { message = server.refuse_text } } }) }
    end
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
        return ok({ fetchExtensions = { extensions = server.exts } })
    elseif q:find("updateExtension", 1, true) then
        server.patches[#server.patches + 1] = { id = v.id, patch = v.p }
        local e = assert(ext_by(v.id), "unknown extension " .. tostring(v.id))
        if v.p.install then e.isInstalled = true end
        if v.p.update then e.hasUpdate = false; e.versionName = "1.4.2" end
        if v.p.uninstall then e.isInstalled = false end
        return ok({ updateExtension = { extension = e } })
    elseif q:find("{extensions{", 1, true) then
        return ok({ extensions = { nodes = server.exts } })
    elseif q:find("sources{", 1, true) then
        local nodes = {}
        for i, e in ipairs(server.exts) do
            if e.isInstalled then
                nodes[#nodes + 1] = { id = tostring(1000 + i), name = e.name, lang = "en", displayName = e.name .. " (EN)",
                    iconUrl = "/icon", supportsLatest = true, isConfigurable = false, contentWarning = "SAFE",
                    extension = { pkgName = e.pkgName, name = e.name, versionName = e.versionName } }
            end
        end
        return ok({ sources = { nodes = nodes } })
    end
    error("Unexpected GraphQL request: " .. q)
end
app.http_direct = http
local function asked(text)
    local n = 0
    for _, q in ipairs(server.calls) do if q:find(text, 1, true) then n = n + 1 end end
    return n
end
local function browse()
    app:showTab("browse", { tab = 2 })
    return app:top()
end
local function ext_rows(b)
    local by_title = {}
    for _, r in ipairs(b:extensionRows()) do if r.title then by_title[r.title] = r end end
    return by_title
end

-- ------------------------------------------------- the KomaHon server
reset_server(SHARED)
check(app.settings:readSetting("suwayomi") == nil and app:suwayomiShared()
    and app:suwayomiConfig().url == SHARED, "no server set: the KomaHon server is used")
-- Opening Browse reads the server's lists (already online, never asked before).
local b = browse()
check(asked("fetchExtensions") == 1 and asked("sources{") == 1, "lists read when Browse opens")
check(asked("__type") == 0, "no introspection on the KomaHon server (its gate refuses it)")
for _, a in ipairs(server.auth) do check(a == false, "no login is sent to the KomaHon server") end
check(app.sources["suwayomi:1001"] and app.sources["suwayomi:1002"] and not app.sources["suwayomi:1003"],
    "its installed sources are loaded")
local rows = ext_rows(b)
check(rows["Extension repos"].subtitle:find("^2 Mihon repos on the KomaHon server"),
    "Browse row: " .. rows["Extension repos"].subtitle)
check(rows.Alpha.button.label == "Update" and rows.Gamma.button.label == "Install", "update and install offered")
check(rows.Beta.button and rows.Beta.button.label == "Remove", "Remove (hide), not Uninstall, on the KomaHon server")
check(rows["Connect a Suwayomi server"] == nil, "nothing to connect: a server is there")

-- Install on demand goes through (the gate allows install and update).
rows.Gamma.button.cb()
check(#server.patches == 1 and server.patches[1].id == "ext.en.gamma" and server.patches[1].patch.install == true,
    "install sent: updateExtension(install: true)")
check(app.sources["suwayomi:1003"], "the new source is there")
-- Uninstalling is not sent at all.
local n_calls = #server.calls
local uninstall_err
app.extensions:uninstall(app.extensions:list()[1], function(err) uninstall_err = err end)
check(#server.calls == n_calls and tostring(uninstall_err):find("KomaHon server", 1, true),
    "uninstall refused here, nothing sent: " .. tostring(uninstall_err))

-- "Remove": only hidden on this device, nothing sent to the server.
n_calls = #server.calls
local lib_manga = { source = "suwayomi:1002", manga = { id = "/m/1", title = "Kept" }, favorite = true }
rows = ext_rows(b)
rows.Beta.button.cb()
check(#server.calls == n_calls and app:hiddenExtensions()["ext.en.beta"] == "Beta", "hidden locally, nothing sent")
check(confirms[#confirms]:find("only hidden on this device", 1, true), "the confirmation says so: " .. confirms[#confirms])
local listed = {}
for _, src in ipairs(app:sourceList()) do listed[src.id] = true end
check(not listed["suwayomi:1002"] and listed["suwayomi:1001"], "hidden source leaves the source list (Browse, search, Migrate)")
check(app.sources["suwayomi:1002"] and not app:sourceGone(lib_manga), "library manga from it still have their source")
rows = ext_rows(b)
check(rows.Beta.subtitle == "Hidden on this device" and rows.Beta.button.label == "Restore"
    and rows["Hidden sources (1)"] == nil, "listed under Hidden sources with Restore")
check(#b:extensionRows() > 0 and (function()
    for _, r in ipairs(b:extensionRows()) do if r.header == "Hidden sources (1)" then return true end end
end)(), "Hidden sources section")
rows.Beta.button.cb()
check(next(app:hiddenExtensions()) == nil and #app:sourceList() >= 2, "restored")

-- Check for updates: the server updates its extensions.
b = browse()
toasts = {}
b:refreshExtensions()
check(#server.patches == 2 and server.patches[2].id == "ext.en.alpha" and server.patches[2].patch.update == true
    and next(server.patches[2].patch, "update") == nil, "updateExtension(update: true) for the one with an update")
check(toasts[#toasts] == "1 extension updated", "told how many were updated: " .. tostring(toasts[#toasts]))
check(app.extensions:updateCount() == 0 and ext_rows(b).Alpha.button.label == "Remove", "no update pending afterwards")
b:refreshExtensions()
check(#server.patches == 2 and toasts[#toasts] == "All extensions are up to date", "nothing to update: said so")
for _, p in ipairs(server.patches) do check(not p.patch.uninstall, "never an uninstall") end

-- A refusal by the server's gate is shown as the server wrote it.
server.exts[#server.exts + 1] = ext("ext.en.delta", "Delta", false)
app.extensions:checkUpdates(nil, { force = true })
server.refuse, server.refuse_text = "updateExtension", "Installing extensions is paused on this server"
messages = {}
ext_rows(browse()).Delta.button.cb()
check(messages[#messages] and messages[#messages]:find("Installing extensions is paused on this server", 1, true)
    and not messages[#messages]:find("rejected the login", 1, true), "403: the server's reason is shown: " .. tostring(messages[#messages]))
server.refuse = nil

-- The repos page: listed, not editable.
app:open("options", { kind = "repos" })
local s = app:top()
ticks()
check(find(s, "Mihon extension repos (on the KomaHon server)"), "section names the KomaHon server")
check(find(s, "Keiyoushi") and find(s, "Yūzōnō"), "its repos are listed")
check(find(s, "The KomaHon server picks its extension repositories"), "the plain line")
check(not find(s, "Add Mihon repo") and not find(s, "KomaHon extension servers") and not find(s, "Add KomaHon server"),
    "nothing to add, no Lua extension servers")
tap(s, "Keiyoushi")
check(messages[#messages]:find("picks its extension repositories", 1, true)
    and not messages[#messages]:find("web interface", 1, true), "a repo's details do not offer removing it")
-- Even asked directly, nothing is sent.
n_calls = #server.calls
local add_err
app.extensions:addSuwayomiRepo("https://example.org/cursed/index.min.json", function(err) add_err = err end)
check(#server.calls == n_calls and tostring(add_err):find("picks its extension repositories", 1, true),
    "adding a repo is refused here, nothing sent")
-- 18+ switch on the page.
app:setPref("show_nsfw", false)
check(find(s, "Show 18+ sources"), "18+ switch on the repos page")
tap(s, "Show 18+ sources")
check(app:pref("show_nsfw") == true, "18+ switch turns show_nsfw on")
tap(s, "Show 18+ sources")
check(app:pref("show_nsfw") == false, "and off again")
app:pop()
for _, q in ipairs(server.calls) do
    check(not (q:find("setSettings", 1, true) or q:find("ExtensionStore(", 1, true) or q:find("restoreBackup", 1, true)
        or q:find("updateSourcePreference", 1, true) or q:find("login(", 1, true)),
        "nothing the KomaHon server refuses was asked: " .. q:sub(1, 60))
end

-- The Suwayomi page says which server is in use and takes an own one.
app:open("options", { kind = "suwayomi" })
s = app:top()
check(find(s, "Using the KomaHon server") and find(s, "Use your own server") and not find(s, "Password"),
    "Suwayomi page on the default server")
inputs = {}
tap(s, "Use your own server")
inputs[1].cb("http://example.org:4567/")
app:pop()

-- ------------------------------------------------------ an own server
local own = app.settings:readSetting("suwayomi")
check(own and own.url == "http://example.org:4567" and not app:suwayomiShared(), "own server set and used")
check(app.settings:readSetting("suwayomi_sources") == nil and next(app.sources) == nil
    and #app.extensions:suwayomiExtensions() == 0, "what the other server listed is forgotten")
own.username, own.password = "me", "secret-pass"
app:setSuwayomiServer(own)
reset_server("http://example.org:4567")

-- Before the first read: guessed from the extensions' repo field.
app.extensions:storeSuwayomiExtensions({ { pkgName = "a", name = "A", lang = "en", installed = true, repo = KEI } })
local list, known = app.extensions:suwayomiRepos()
check(#list == 1 and not known, "unknown list guessed from extensions")

app:open("options", { kind = "repos" })
s = app:top()
check(s.mihon_state == "loading", "repo list read when the page opens (already online)")
ticks()
check(s.mihon_state == "done", "read done")
check(find(s, "Mihon extension repos (on your Suwayomi server)"), "section names your server")
check(find(s, "Keiyoushi") and find(s, "Yūzōnō") and find(s, KEI), "Suwayomi repos listed with names and URLs")
check(not find(s, "picks its extension repositories"), "no KomaHon line on an own server")
check(server.auth[#server.auth] and tostring(server.auth[#server.auth]):find("^Basic "), "the own server gets its login")
check(#(app.settings:readSetting("suwayomi_repos") or {}) == 2, "list kept for offline use")
local reads = asked("extensionStores{")
s:refresh(); s:refresh()
check(asked("extensionStores{") == reads, "redraws do not ask the server again")

-- Add a Mihon repo: goes to the Suwayomi server.
inputs, toasts = {}, {}
tap(s, "Add Mihon repo")
check(#inputs == 1 and inputs[1].title:find("Mihon", 1, true), "asks for the repo URL")
inputs[1].cb("https://example.org/cursed/index.min.json")
check(server.sent[1] == "https://example.org/cursed/index.min.json", "addExtensionStore sent to Suwayomi")
check(find(s, "Cursed") and #(app.settings:readSetting("suwayomi_repos")) == 3, "new repo listed")
check(toasts[#toasts] and toasts[#toasts]:find("Repo added", 1, true), "told it was added")
check(#app.extensions:suwayomiExtensions() == 3, "extensions reloaded from the server")
-- Same repo again (other URL form): nothing sent.
tap(s, "Add Mihon repo")
inputs[2].cb("https://example.org/cursed/repo.json")
check(#server.sent == 1 and toasts[#toasts]:find("already has", 1, true), "already there: nothing sent")
-- Not https.
tap(s, "Add Mihon repo")
inputs[3].cb("http://example.org/x/index.min.json")
check(#server.sent == 1 and messages[#messages]:find("https://", 1, true), "plain http refused")
-- An own server behind a similar gate: its reason is shown.
server.refuse, server.refuse_text = "addExtensionStore", "Repositories are managed by the administrator"
tap(s, "Add Mihon repo")
inputs[4].cb("https://example.org/other/index.min.json")
check(messages[#messages]:find("Repositories are managed by the administrator", 1, true),
    "403 on an own server: its reason is shown: " .. messages[#messages])
server.refuse = nil
-- Server down: reload shows the error, the list stays.
server.down = true
tap(s, "Reload from server")
check(s.mihon_state == "error" and find(s, "Could not load") and find(s, "Keiyoushi"), "error shown, list kept")
server.down = false
app:pop()

-- Extensions can be removed on an own server.
rows = ext_rows(browse())
check(rows["Extension repos"].subtitle:find("^3 Mihon repos on your Suwayomi server"), "Browse row: " .. rows["Extension repos"].subtitle)
check(rows.Beta.button and rows.Beta.button.label == "Uninstall", "Uninstall offered on an own server")
rows.Beta.button.cb()
check(server.patches[#server.patches].id == "ext.en.beta" and server.patches[#server.patches].patch.uninstall == true,
    "uninstall sent after the confirmation")
check(confirms[#confirms]:find("from your server", 1, true) and next(app:hiddenExtensions()) == nil,
    "a real uninstall, nothing hidden")

-- Back to the KomaHon server.
app:open("options", { kind = "suwayomi" })
s = app:top()
check(find(s, "Server URL") and find(s, "Password") and find(s, "Use the KomaHon server") and not find(s, "secret-pass"),
    "Suwayomi page on an own server")
tap(s, "Use the KomaHon server")
check(app.settings:readSetting("suwayomi") == nil and app:suwayomiShared() and app:suwayomiConfig().url == SHARED,
    "the own server's address and login are forgotten")
check(app.settings:readSetting("suwayomi_repos") == nil and app.settings:readSetting("suwayomi_sources") == nil
    and next(app.sources) == nil, "and so is what it listed")
check(find(s, "Using the KomaHon server"), "the page shows the KomaHon server again")

print("Extension repos page checks passed: " .. count)
os.exit(0)
