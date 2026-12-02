-- Suwayomi-Server bridge: real Mihon/Keiyoushi extensions through a
-- self-hosted server (https://github.com/Suwayomi/Suwayomi-Server).
-- Pure module: no UI requires. All network goes through the `http` object
-- (see CONTRACT.md); plain http:// is allowed only for the configured server.
--
-- Verified live against Suwayomi-Server v2.4.2373 (Extension API 1.6 schema:
-- extension stores, contentWarning, fetchMangaAndChapters). Older servers
-- (v2.0-v2.2: settings.extensionRepos, isNsfw, fetchManga/fetchChapters) are
-- detected with one introspection request and use the legacy field names.
local json = require("dkjson")

local Suwayomi = {}
Suwayomi.__index = Suwayomi
Suwayomi.VERSION = 1
Suwayomi.ID_PREFIX = "suwayomi:"
Suwayomi.KEIYOUSHI_REPO = "https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json"
Suwayomi.LOCAL_SOURCE_ID = "0"

local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local EMPTY_OBJECT = setmetatable({}, { __jsontype = "object" })

local function log(fmt, ...)
    io.stdout:write("[Suwayomi] " .. string.format(fmt, ...) .. "\n")
    io.stdout:flush()
end

-- Minimal RFC 4648 base64 (Basic auth header).
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = s:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1 = math.floor(n / 262144) % 64
        local c2 = math.floor(n / 4096) % 64
        local c3 = math.floor(n / 64) % 64
        local c4 = n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=") .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end
Suwayomi._base64 = base64

local function str(v)
    if type(v) == "string" then return v end
    if type(v) == "number" then return tostring(v) end
    return nil
end

local function nonempty(v)
    v = str(v)
    if v and v ~= "" then return v end
    return nil
end

-- Suwayomi internal ids (manga, chapter) are GraphQL Int. Source ids are
-- LongString (64-bit): keep them as strings, never convert to Lua numbers.
local function int_id(v, what)
    local s = str(v)
    assert(s and s:match("^%d+$") and #s <= 10, "Invalid Suwayomi " .. (what or "id"))
    return tonumber(s)
end

local function long_id(v)
    local s = str(v)
    assert(s and s:match("^%-?%d+$") and #s <= 20, "Invalid Suwayomi source id")
    return s
end

-- Timestamps: Suwayomi gives LongString, usually milliseconds (uploadDate,
-- lastReadAt) and sometimes seconds (inLibraryAt). Return unix seconds.
local function seconds(v)
    local n = tonumber(v)
    if not n or n <= 0 then return nil end
    if n > 1e11 then n = n / 1000 end
    return math.floor(n)
end
Suwayomi._seconds = seconds

local STATUS = {
    ONGOING = "ongoing", COMPLETED = "completed", ON_HIATUS = "hiatus",
    CANCELLED = "cancelled", PUBLISHING_FINISHED = "publishing_finished",
    LICENSED = "unknown", UNKNOWN = "unknown",
}

---------------------------------------------------------------------------
-- Which server
---------------------------------------------------------------------------

local function server_key(url)
    if type(url) ~= "string" then return nil end
    url = url:gsub("%s+", ""):gsub("/+$", ""):gsub("/api/graphql$", ""):gsub("/+$", "")
    local scheme, rest = url:match("^(%a+)://(.+)$")
    if not scheme then scheme, rest = "http", url end
    if rest == "" then return nil end
    return scheme:lower() .. "://" .. rest:lower()
end

--- The KomaHon server: the Suwayomi server used until the reader sets their
-- own. `suwayomi_url` of buildconfig.lua (buildconfig.local.lua wins), or
-- $MANGA_LIBRARY_SUWAYOMI_URL ("none": no default server). nil when unset.
function Suwayomi.defaultUrl(plugin_dir)
    local url = os.getenv("MANGA_LIBRARY_SUWAYOMI_URL")
    if not url then
        for _, name in ipairs({ "buildconfig.lua", "buildconfig.local.lua" }) do
            local ok, t = pcall(dofile, (plugin_dir or HERE) .. name)
            if ok and type(t) == "table" and t.suwayomi_url ~= nil then url = t.suwayomi_url end
        end
    end
    if type(url) ~= "string" or not url:match("^https://[^%s/]+%.[^%s]+$") then return nil end
    return (url:gsub("/+$", ""))
end

--- The server to talk to: the reader's own (settings key `suwayomi`, used
-- as stored), else the KomaHon server, without a login. A config for the
-- KomaHon server has `shared = true`: it is the same server for everybody,
-- so nothing that changes it is offered (see Suwayomi.SHARED_NOTE).
-- Returns cfg (nil: no server at all), shared.
function Suwayomi.config(settings, plugin_dir)
    local own = settings and settings:readSetting("suwayomi")
    local default = Suwayomi.defaultUrl(plugin_dir)
    if type(own) == "table" and nonempty(own.url) then
        -- The KomaHon server's public address is the shared server even with
        -- a stored login: its gate refuses changes from everybody, and the
        -- login is not needed (admin access is through SSH, not this address).
        if default and server_key(own.url) == server_key(default) then
            local cfg = {}
            for k, v in pairs(own) do cfg[k] = v end
            cfg.username, cfg.password, cfg.auth_mode = nil, nil, "none"
            cfg.shared = true
            return cfg, true
        end
        return own, false
    end
    if not default then return nil, false end
    return { url = default, auth_mode = "none", avif_proxy = true, shared = true }, true
end

Suwayomi.SHARED_NAME = "KomaHon server"
Suwayomi.SHARED_NOTE = "The KomaHon server picks its extension repositories"

---------------------------------------------------------------------------
-- Client
---------------------------------------------------------------------------

-- cfg = { url = "http://host:4567[/subpath]", username =, password =,
--         auth_mode = "basic"|"ui_login"|"none" (default: basic when a
--         username is set), page_format = "image/jpeg"|nil (server-side
--         conversion of page images), include_nsfw = bool }
function Suwayomi.new(http, cfg)
    cfg = cfg or {}
    local url = assert(nonempty(cfg.url), "Suwayomi server URL is not set")
    url = url:gsub("%s+", ""):gsub("/+$", "")
    if not url:match("^https?://") then url = "http://" .. url end
    local scheme, host, path = url:match("^(https?)://([^/?#]+)(.*)$")
    assert(scheme and host and not host:find("@", 1, true),
        "Suwayomi URL must look like http://host:4567 (no credentials in the URL)")
    assert(path == "" or path:match("^/[%w%-._~/%%]*$"), "Suwayomi URL must not contain a query")
    path = path:gsub("/api/graphql$", ""):gsub("/+$", "")
    local self = setmetatable({}, Suwayomi)
    self.http = http
    self.origin = scheme .. "://" .. host
    self.path = path
    self.base = self.origin .. path
    self.allow_http = scheme == "http"
    self.username = nonempty(cfg.username)
    self.password = str(cfg.password) or ""
    self.auth_mode = cfg.auth_mode or (self.username and "basic" or "none")
    assert(self.auth_mode == "basic" or self.auth_mode == "ui_login" or self.auth_mode == "none",
        "Unknown Suwayomi auth mode")
    self.page_format = nonempty(cfg.page_format)
    self.include_nsfw = cfg.include_nsfw ~= false
    self.max_bytes = cfg.max_bytes or 16 * 1024 * 1024
    -- avif_proxy: the server has suwayomi-jpeg-proxy (komahon-backend)
    -- under /jpeg/ (AVIF pages, e.g. Hitomi, become JPEG for KOReader).
    self.avif_proxy = cfg.avif_proxy == true
    -- verify_ids=false trusts cached numeric ids without asking (tests).
    self.verify_ids = cfg.verify_ids ~= false
    self.direct_images = cfg.direct_images ~= false
    -- shared: the KomaHon server (Suwayomi.config). Requests that would
    -- change it for everybody are not sent.
    self.shared = cfg.shared == true
    return self
end

-- Headers that must accompany every request to the server, including image
-- requests (pages, covers, icons) made later by the downloader.
function Suwayomi:authHeaders()
    if self.auth_mode == "basic" and self.username then
        return { Authorization = "Basic " .. base64(self.username .. ":" .. self.password) }
    elseif self.auth_mode == "ui_login" and self.access_token then
        return { Authorization = "Bearer " .. self.access_token }
    end
    return {}
end

-- Absolute URL for a server-relative path such as /api/v1/manga/1/thumbnail.
-- A server configured with a subpath already includes it; a reverse proxy
-- prefix that the server does not know about is added here.
function Suwayomi:absolute(path)
    path = str(path)
    if not path or path == "" then return nil end
    if path:match("^https?://") then return path end
    if path:sub(1, 1) ~= "/" then path = "/" .. path end
    if self.path ~= "" and path:sub(1, #self.path + 1) == self.path .. "/" then
        return self.origin .. path
    end
    return self.base .. path
end

-- Image URL as the e-reader should fetch it, plus the direct URL as a
-- fallback when it goes through the AVIF converter.
function Suwayomi:imageUrl(path)
    local url = self:absolute(path)
    local api = self.base .. "/api/v1/"
    if self.avif_proxy and url and url:sub(1, #api) == api then
        return self.base .. "/jpeg" .. url:sub(#self.base + 1), url
    end
    return url
end

local function auth_error(code)
    return "Suwayomi rejected the login (HTTP " .. tostring(code)
        .. "); check username, password and auth mode"
end

-- The reason in a refusal body, or nil when it has none.
local function refusal(body)
    if type(body) ~= "string" or body == "" then return nil end
    local data = json.decode(body)
    local first = type(data) == "table" and type(data.errors) == "table" and data.errors[1]
    local msg = type(first) == "table" and first.message or first
    if type(msg) ~= "string" then return nil end
    msg = (msg:match("^([^\r\n]*)") or msg):gsub("^%s+", ""):gsub("%s+$", "")
    return msg ~= "" and msg:sub(1, 300) or nil
end
Suwayomi._refusal = refusal

function Suwayomi:_post(http, payload)
    local headers = { ["Content-Type"] = "application/json", Accept = "application/json" }
    for k, v in pairs(self:authHeaders()) do headers[k] = v end
    local res = (http or self.http):request({
        url = self.base .. "/api/graphql", method = "POST", headers = headers,
        body = json.encode(payload), allow_http = self.allow_http, full = true,
        ok_codes = { 200, 400, 401, 403, 404, 500 }, max_bytes = self.max_bytes,
    })
    local code = tonumber(res.code) or 200
    local rh = res.headers or {}
    if code == 403 then
        -- A gate in front of the server (the KomaHon server has one) says
        -- why it refused: { "errors": [ { "message": "..." } ] }.
        local refused = refusal(res.body)
        if refused then return nil, "Suwayomi: " .. refused end
    end
    if code == 401 or code == 403 or (code == 404 and (rh["www-authenticate"] or rh["WWW-Authenticate"])) then
        return nil, auth_error(code), true
    end
    if code == 404 then
        return nil, "No Suwayomi GraphQL API at " .. self.base .. " (HTTP 404); check the server URL"
    end
    self:_remember_cookies(res)
    local data, _, err = json.decode(res.body or "")
    if err or type(data) ~= "table" then
        return nil, "Suwayomi returned an invalid response (HTTP " .. code .. ")"
    end
    if type(data.errors) == "table" and #data.errors > 0 then
        local msgs = {}
        for _, e in ipairs(data.errors) do
            local m = type(e) == "table" and tostring(e.message) or tostring(e)
            -- Server exceptions carry a Java stack trace after the first line.
            m = m:match("^([^\r\n]*)") or m
            msgs[#msgs + 1] = m:gsub("^Exception while fetching data %(([^)]*)%) : ", "%1: ")
        end
        local msg = table.concat(msgs, "; ")
        local unauthorized = msg:lower():find("unauthorized", 1, true) ~= nil
        return nil, "Suwayomi: " .. msg, unauthorized
    end
    if type(data.data) ~= "table" then
        return nil, "Suwayomi returned no data (HTTP " .. code .. ")"
    end
    return data.data
end

function Suwayomi:login(http)
    assert(self.auth_mode == "ui_login", "login() is only used for the UI_LOGIN auth mode")
    assert(self.username, "Suwayomi username is not set")
    self.access_token = nil
    local data, err = self:_post(http, {
        query = "mutation($u:String!,$p:String!){login(input:{username:$u,password:$p}){accessToken refreshToken}}",
        variables = { u = self.username, p = self.password },
    })
    if not data then
        error(err:find("rejected the login", 1, true) and err
            or ("Suwayomi rejected the login: " .. err:gsub("^Suwayomi: ", "")), 0)
    end
    local token = data.login and nonempty(data.login.accessToken)
    assert(token and not token:find("[%z\r\n]"), "Suwayomi login returned no token")
    self.access_token = token
    self.refresh_token = nonempty(data.login.refreshToken)
    self.token_time = os.time()
    return token
end

-- Access tokens live 5 minutes by default (server.jwtTokenExpiry). Renew
-- them well before that so page URLs handed to the downloader stay valid.
Suwayomi.TOKEN_RENEW_AFTER = 180

function Suwayomi:_renew_token(http)
    if self.refresh_token then
        local refresh = self.refresh_token
        self.access_token = nil
        local data = self:_post(http, {
            query = "mutation($t:String!){refreshToken(input:{refreshToken:$t}){accessToken}}",
            variables = { t = refresh },
        })
        local token = data and data.refreshToken and nonempty(data.refreshToken.accessToken)
        if token and not token:find("[%z\r\n]") then
            self.access_token, self.token_time = token, os.time()
            return token
        end
    end
    return self:login(http)
end

-- Run a GraphQL document. Raises a readable error string on failure.
function Suwayomi:gql(query, variables, http)
    if self.auth_mode == "ui_login" then
        if not self.access_token then self:login(http)
        elseif os.time() - (self.token_time or 0) > Suwayomi.TOKEN_RENEW_AFTER then self:_renew_token(http) end
    end
    local payload = { query = query, variables = variables or EMPTY_OBJECT }
    local data, err, unauthorized = self:_post(http, payload)
    if not data and unauthorized and self.auth_mode == "ui_login" then
        self:login(http) -- token expired: one fresh login, then retry once
        data, err = self:_post(http, payload)
    end
    if not data then error(err, 0) end
    return data
end

-- One introspection request (the server rejects bigger ones) decides which
-- schema generation we talk to.
function Suwayomi:schema(http)
    if self._schema then return self._schema end
    if self.shared then
        -- The KomaHon server runs the current schema; its gate does not
        -- let introspection through.
        self._schema = { stores = true, fetch_both = true, legacy_fetch = false }
        return self._schema
    end
    local ok, data = pcall(self.gql, self, '{__type(name:"Mutation"){fields{name}}}', nil, http)
    local names = {}
    if ok and data.__type and type(data.__type.fields) == "table" then
        for _, f in ipairs(data.__type.fields) do names[f.name] = true end
    elseif not ok and tostring(data):find("rejected the login", 1, true) then
        error(data, 0)
    end
    if not next(names) then
        -- Introspection disabled: assume the current schema.
        names = { addExtensionStore = true, fetchMangaAndChapters = true }
    end
    self._schema = {
        stores = names.addExtensionStore == true,              -- Extension API 1.6+
        fetch_both = names.fetchMangaAndChapters == true,
        legacy_fetch = names.fetchManga == true and names.fetchChapters == true,
    }
    return self._schema
end

function Suwayomi:about(http)
    local data = self:gql("{aboutServer{name version buildType buildTime github}}", nil, http)
    local a = data.aboutServer or {}
    return { name = a.name, version = a.version, build_type = a.buildType,
        build_time = seconds(a.buildTime), github = a.github }
end

---------------------------------------------------------------------------
-- Sources
---------------------------------------------------------------------------

local function warning_fields(modern)
    return modern and "contentWarning" or "isNsfw"
end

local function nsfw_of(node)
    if node.contentWarning ~= nil then return node.contentWarning == "NSFW", (tostring(node.contentWarning)):lower() end
    if node.isNsfw ~= nil then return node.isNsfw == true, node.isNsfw and "nsfw" or "safe" end
    return false, "unknown"
end

function Suwayomi:_source_entry(s)
    local nsfw, warning = nsfw_of(s)
    local ext = type(s.extension) == "table" and s.extension or {}
    return {
        id = long_id(s.id), name = str(s.name) or "?", display_name = str(s.displayName) or str(s.name),
        lang = str(s.lang) or "all", icon_url = self:absolute(s.iconUrl), icon_headers = self:authHeaders(),
        supports_latest = s.supportsLatest == true, nsfw = nsfw, content_warning = warning,
        configurable = s.isConfigurable == true, pkg = str(ext.pkgName), extension = str(ext.name),
        extension_version = str(ext.versionName),
    }
end

-- opts.include_local: also list Suwayomi's "Local source" (files on the server).
function Suwayomi:sources(opts, http)
    opts = opts or {}
    local modern = self:schema(http).stores
    local data = self:gql("{sources{nodes{id name lang displayName iconUrl supportsLatest isConfigurable "
        .. warning_fields(modern) .. " extension{pkgName name versionName}}}}", nil, http)
    local out = {}
    for _, s in ipairs(data.sources and data.sources.nodes or {}) do
        local entry = self:_source_entry(s)
        if (entry.id ~= Suwayomi.LOCAL_SOURCE_ID or opts.include_local)
            and (self.include_nsfw or not entry.nsfw) then
            out[#out + 1] = entry
        end
    end
    table.sort(out, function(a, b)
        if a.lang ~= b.lang then return a.lang < b.lang end
        return a.display_name:lower() < b.display_name:lower()
    end)
    return out
end

---------------------------------------------------------------------------
-- Manga / chapter mapping
---------------------------------------------------------------------------

local MANGA_FIELDS = "id title url realUrl thumbnailUrl inLibrary sourceId"
local DETAIL_FIELDS = MANGA_FIELDS .. " author artist description genre status initialized"
local CHAPTER_FIELDS = "id name url realUrl chapterNumber uploadDate scanlator sourceOrder pageCount isRead lastPageRead isBookmarked mangaId"

-- Detail fields for this server. updateStrategy (the extension's word that
-- a manga never gets new chapters: ONLY_FETCH_ONCE, used by gallery
-- sources) is asked only of servers with the current schema; servers from
-- before fetchMangaAndChapters may not know the field.
function Suwayomi:_detailFields(http)
    local schema = self:schema(http)
    return schema.fetch_both and (DETAIL_FIELDS .. " updateStrategy") or DETAIL_FIELDS
end

function Suwayomi:_item(m)
    local id = tostring(int_id(m.id, "manga id"))
    return {
        id = id, title = str(m.title) or "Untitled",
        url = nonempty(m.realUrl) or (self.base .. "/manga/" .. id),
        cover_url = (self:imageUrl(m.thumbnailUrl)), cover_headers = self:authHeaders(),
        source_url = str(m.url), in_library = m.inLibrary == true,
        suwayomi_source = str(m.sourceId),
    }
end

function Suwayomi:_details(m)
    local item = self:_item(m)
    local genres = {}
    for _, g in ipairs(type(m.genre) == "table" and m.genre or {}) do
        if type(g) == "string" and g ~= "" then genres[#genres + 1] = g end
    end
    item.author = nonempty(m.author)
    item.artist = nonempty(m.artist)
    item.description = nonempty(m.description)
    item.genres = genres
    item.status = STATUS[m.status] or "unknown"
    if m.updateStrategy == "ONLY_FETCH_ONCE" then item.update_strategy = "fetch_once"
    elseif m.updateStrategy == "ALWAYS_UPDATE" then item.update_strategy = "always" end
    return item
end

-- The chapter number of a chapter called `name`, given the number the server
-- recognised. Number recognition can pick the wrong digits ("Group 2 Chapter
-- 386" -> 2), so a "Chapter N"/"Ch. N" in the name wins. A name can hold more
-- than one ("Ch. 31.5 - Special Chapter 2"): the server's number stays when
-- the name says it too, otherwise the first one counts.
function Suwayomi.chapterNumber(name, number)
    number = tonumber(number)
    if number and number < 0 then number = nil end
    local lower, first, first_at = (name or ""):lower(), nil, nil
    for _, pattern in ipairs({ "()chapter%s*(%d+%.?%d*)", "()ch%.%s*(%d+%.?%d*)" }) do
        for at, digits in lower:gmatch(pattern) do
            local n = tonumber(digits)
            if n and n == number then return number end
            if n and (not first_at or at < first_at) then first, first_at = n, at end
        end
    end
    return first or number
end

function Suwayomi:_chapter(c)
    local id = tostring(int_id(c.id, "chapter id"))
    local number = Suwayomi.chapterNumber(str(c.name), c.chapterNumber)
    return {
        id = id, title = str(c.name) or ("Chapter " .. (number or "?")),
        url = nonempty(c.realUrl) or str(c.url), source_url = str(c.url), number = number,
        date_upload = seconds(c.uploadDate), scanlator = nonempty(c.scanlator),
        source_order = tonumber(c.sourceOrder), page_count = tonumber(c.pageCount),
        read = c.isRead == true, last_page_read = tonumber(c.lastPageRead),
        bookmarked = c.isBookmarked == true, manga_id = str(c.mangaId),
    }
end

-- Newest first. Suwayomi numbers sourceOrder from the oldest chapter
-- (1 = oldest, verified on v2.4 with MangaPill and MangaDex).
local function sort_chapters(list)
    table.sort(list, function(a, b)
        local x, y = a.source_order or -1, b.source_order or -1
        if x ~= y then return x > y end
        return tonumber(a.id) > tonumber(b.id)
    end)
    return list
end

function Suwayomi:browse(source_id, kind, page, query, filters, http)
    local data = self:gql([[mutation($s:LongString!,$t:FetchSourceMangaType!,$p:Int!,$q:String,$f:[FilterChangeInput!]){
fetchSourceManga(input:{source:$s,type:$t,page:$p,query:$q,filters:$f}){hasNextPage mangas{]] .. MANGA_FIELDS .. "}}}",
        { s = long_id(source_id), t = kind, p = math.max(1, math.floor(tonumber(page) or 1)),
          q = query, f = filters }, http)
    local r = data.fetchSourceManga or {}
    local items, seen = {}, {}
    for _, m in ipairs(r.mangas or {}) do
        local item = self:_item(m)
        if not seen[item.id] then
            seen[item.id] = true
            items[#items + 1] = item
        end
    end
    return { items = items, has_next = r.hasNextPage == true }
end

function Suwayomi:manga(manga_id, fetch, http)
    local id = int_id(manga_id, "manga id")
    local schema = self:schema(http)
    local fields = self:_detailFields(http)
    if fetch then
        local ok, data = pcall(function()
            if schema.fetch_both or not schema.legacy_fetch then
                return self:gql("mutation($id:Int!){fetchMangaAndChapters(input:{id:$id,fetchManga:true,fetchChapters:false}){manga{"
                    .. fields .. "}}}", { id = id }, http).fetchMangaAndChapters.manga
            end
            return self:gql("mutation($id:Int!){fetchManga(input:{id:$id}){manga{" .. fields .. "}}}",
                { id = id }, http).fetchManga.manga
        end)
        if ok and type(data) == "table" then return self:_details(data) end
        log("details refresh failed, using server cache: %s", tostring(data))
        local cached = self:gql("query($id:Int!){manga(id:$id){" .. fields .. "}}", { id = id }, http).manga
        if not (cached and cached.initialized) then error(data, 0) end
        local d = self:_details(cached)
        d.stale = true
        return d
    end
    return self:_details(self:gql("query($id:Int!){manga(id:$id){" .. fields .. "}}", { id = id }, http).manga)
end

-- fetch=true asks the server to refresh the list from the source first.
function Suwayomi:chapterList(manga_id, fetch, http)
    local id = int_id(manga_id, "manga id")
    local rows
    if fetch then
        local schema = self:schema(http)
        local ok, res = pcall(function()
            if schema.fetch_both or not schema.legacy_fetch then
                return self:gql("mutation($id:Int!){fetchMangaAndChapters(input:{id:$id,fetchManga:false,fetchChapters:true}){chapters{"
                    .. CHAPTER_FIELDS .. "}}}", { id = id }, http).fetchMangaAndChapters.chapters
            end
            return self:gql("mutation($id:Int!){fetchChapters(input:{mangaId:$id}){chapters{" .. CHAPTER_FIELDS .. "}}}",
                { id = id }, http).fetchChapters.chapters
        end)
        if ok and type(res) == "table" then rows = res
        else
            log("chapter refresh failed, using server cache: %s", tostring(res))
            rows = self:gql("query($id:Int!){chapters(condition:{mangaId:$id}){nodes{" .. CHAPTER_FIELDS .. "}}}",
                { id = id }, http).chapters.nodes or {}
            if #rows == 0 then error(res, 0) end
        end
    else
        rows = self:gql("query($id:Int!){chapters(condition:{mangaId:$id}){nodes{" .. CHAPTER_FIELDS .. "}}}",
            { id = id }, http).chapters.nodes or {}
    end
    local out = {}
    for _, c in ipairs(rows) do out[#out + 1] = self:_chapter(c) end
    return sort_chapters(out)
end

-- Page image URLs served (and cached) by the server itself.
function Suwayomi:pageList(chapter_id, http)
    local id = int_id(chapter_id, "chapter id")
    local query, vars
    if self.page_format then
        query = "mutation($id:Int!,$f:String){fetchChapterPages(input:{chapterId:$id,format:$f}){pages chapter{id pageCount}}}"
        vars = { id = id, f = self.page_format }
    else
        query = "mutation($id:Int!){fetchChapterPages(input:{chapterId:$id}){pages chapter{id pageCount}}}"
        vars = { id = id }
    end
    local r = self:gql(query, vars, http).fetchChapterPages or {}
    local headers = self:authHeaders()
    local pages = {}
    for _, p in ipairs(r.pages or {}) do
        local url, direct = self:imageUrl(p)
        assert(url and not url:find("[%z\r\n]"), "Invalid Suwayomi page URL")
        pages[#pages + 1] = { url = url, headers = headers, allow_http = self.allow_http,
            fallback_urls = direct and { direct } or nil }
    end
    assert(#pages > 0, "Suwayomi returned no pages for this chapter")
    self:_add_direct(id, pages, http)
    return pages
end

-- The KomaHon gate (komahon-backend) also tells where each page image lives
-- on the source's own site. The reader then downloads it from there and asks
-- the server only when that fails: images are most of the traffic, and the
-- server's address is less likely to be blocked by sites when readers fetch
-- their own pages. Servers without the gate answer 404 once and are not
-- asked again.
function Suwayomi:_add_direct(chapter_id, pages, http)
    if self.no_direct or self.direct_images == false then return end
    local ok, res = pcall(function()
        return (http or self.http):request({
            url = self.base .. "/komahon/v1/chapter/" .. tostring(chapter_id) .. "/pages",
            headers = self:authHeaders(), allow_http = self.allow_http, full = true,
            ok_codes = { 200, 404, 405 }, attempts = 1, timeout = 15,
        })
    end)
    if not ok or type(res) ~= "table" then
        log("page addresses not available: %s", tostring(res))
        return
    end
    if res.code ~= 200 then self.no_direct = true; return end
    local data = json.decode(res.body or "")
    if type(data) ~= "table" or type(data.pages) ~= "table" or #data.pages ~= #pages then return end
    local referer = type(data.referer) == "string" and data.referer:match("^https?://[^%s]+$") or nil
    local n = 0
    for i, page in ipairs(pages) do
        local u = data.pages[i]
        if type(u) == "string" and u:match("^https://[^%s]+$") and not u:find("[%z\r\n]") then
            page.direct = { url = u, headers = referer and { Referer = referer } or {} }
            n = n + 1
        end
    end
    log("chapter %s: %d of %d pages can be downloaded from the source", tostring(chapter_id), n, #pages)
end

function Suwayomi:setInLibrary(manga_id, in_library, http)
    local data = self:gql("mutation($id:Int!,$v:Boolean!){updateManga(input:{id:$id,patch:{inLibrary:$v}}){manga{id inLibrary}}}",
        { id = int_id(manga_id, "manga id"), v = in_library and true or false }, http)
    return data.updateManga and data.updateManga.manga and data.updateManga.manga.inLibrary == true
end

-- Mark chapters read/unread on the server (keeps Suwayomi/Mihon in sync).
function Suwayomi:setChaptersRead(chapter_ids, read, http)
    local ids = {}
    for _, c in ipairs(chapter_ids) do ids[#ids + 1] = int_id(c, "chapter id") end
    if #ids == 0 then return true end
    self:gql("mutation($ids:[Int!]!,$r:Boolean!){updateChapters(input:{ids:$ids,patch:{isRead:$r}}){chapters{id}}}",
        { ids = ids, r = read and true or false }, http)
    return true
end

---------------------------------------------------------------------------
-- Mihon URLs <-> Suwayomi ids
---------------------------------------------------------------------------
-- Library entries made by this plugin use the source's own manga/chapter
-- URLs as ids (exactly what Mihon stores), so a manga synced from a phone
-- and the same manga browsed through Suwayomi are one entry, and read state
-- survives a switch to another server. Suwayomi's numeric ids are looked up
-- (and cached as `suwayomi_id`) only when a request needs them.

local MODULE_DIR = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"

-- Remember the session cookies Suwayomi sets: multipart uploads under
-- BASIC_AUTH must echo its CSRF cookie (GraphQLController.execute).
function Suwayomi:_remember_cookies(res)
    local sc = res and res.headers and (res.headers["set-cookie"] or res.headers["Set-Cookie"])
    if type(sc) ~= "string" then return end
    local parts = {}
    for name, value in sc:gmatch("([%w%-_]+)=([^;,%s]+)") do
        if name == "JSESSIONID" or name == "suwayomi-basic-csrf" then parts[#parts + 1] = name .. "=" .. value end
    end
    if #parts > 0 then self.cookie = table.concat(parts, "; ") end
end

local function is_numeric_id(v)
    local s = str(v)
    return s ~= nil and s:match("^%d+$") ~= nil and #s <= 10
end

-- Numeric id of the manga with this source URL, or nil when the server has
-- never seen it.
function Suwayomi:findManga(source_id, url, http)
    local data = self:gql("query($s:LongString!,$u:String!){mangas(condition:{sourceId:$s,url:$u}){nodes{id}}}",
        { s = long_id(source_id), u = assert(str(url), "manga URL required") }, http)
    local node = data.mangas and data.mangas.nodes and data.mangas.nodes[1]
    return node and int_id(node.id, "manga id") or nil
end

-- Create manga rows from Mihon URLs: Suwayomi has no "add by URL" call, so
-- upload a backup holding only these manga (not favourites, so the
-- server's own library stays untouched). list = { {url=, title=}, ... }
function Suwayomi:createManga(source_id, list, source_name, http)
    local Backup = dofile(MODULE_DIR .. "backup.lua")
    local Gzip = dofile(MODULE_DIR .. "gzip.lua")
    local sid = long_id(source_id)
    local manga = {}
    for _, m in ipairs(list) do
        manga[#manga + 1] = { source = sid, url = assert(str(m.url), "manga URL required"),
            title = str(m.title) or str(m.url), favorite = false }
    end
    local file = Gzip.deflate(Backup.encode({ backupManga = manga,
        backupSources = { { sourceId = sid, name = str(source_name) or sid } } }))
    if not self.cookie then self:gql("{aboutServer{version}}", nil, http) end
    local boundary = "----mangalibrary" .. tostring(os.time()) .. tostring(math.random(100000, 999999))
    local operations = json.encode({
        query = "mutation($b:Upload!){restoreBackup(input:{backup:$b}){id status{state}}}",
        variables = { b = json.null } })
    local body = table.concat({
        "--" .. boundary, 'Content-Disposition: form-data; name="operations"', "", operations,
        "--" .. boundary, 'Content-Disposition: form-data; name="map"', "", '{"0":["variables.b"]}',
        "--" .. boundary, 'Content-Disposition: form-data; name="0"; filename="mangalibrary-link.tachibk"',
        "Content-Type: application/octet-stream", "", file,
        "--" .. boundary .. "--", "" }, "\r\n")
    local headers = { ["Content-Type"] = "multipart/form-data; boundary=" .. boundary, Accept = "application/json",
        Cookie = self.cookie }
    for k, v in pairs(self:authHeaders()) do headers[k] = v end
    local res = (http or self.http):request({
        url = self.base .. "/api/graphql", method = "POST", headers = headers, body = body,
        allow_http = self.allow_http, full = true, ok_codes = { 200, 400, 401, 403, 500 }, max_bytes = self.max_bytes,
    })
    local code = tonumber(res.code) or 200
    if code == 401 or code == 403 then
        self.cookie = nil
        local refused = code == 403 and refusal(res.body)
        error(refused and ("Suwayomi: " .. refused)
            or ("Suwayomi refused the upload (HTTP " .. code .. "): " .. tostring(res.body or ""):sub(1, 80)), 0)
    end
    local data = json.decode(res.body or "")
    if type(data) ~= "table" or type(data.data) ~= "table" or not data.data.restoreBackup then
        local msg = type(data) == "table" and type(data.errors) == "table" and data.errors[1]
            and tostring(data.errors[1].message):match("^([^\r\n]*)") or ("HTTP " .. code)
        error("Suwayomi could not add the manga: " .. msg, 0)
    end
    local id = data.data.restoreBackup.id
    local socket_ok, socket = pcall(require, "socket")
    for _ = 1, 60 do
        local st = self:gql("query($id:String!){restoreStatus(id:$id){state}}", { id = tostring(id) }, http).restoreStatus
        local state = st and st.state or "SUCCESS"
        if state == "SUCCESS" then return true end
        if state == "FAILURE" then error("Suwayomi could not add the manga (restore failed)", 0) end
        if socket_ok then socket.sleep(0.5) end
    end
    error("Suwayomi took too long to add the manga", 0)
end

-- Numeric manga id for a library manga (id = Mihon URL). Creates the row
-- when the server has never seen this manga (synced from another device).
-- A cached numeric id is trusted only once it is known to still name the
-- same manga or chapter: after the server's database is rebuilt, the same
-- small numbers belong to other manga. Checked once per id per session.
function Suwayomi:_cached_id(kind, cached, url, source_id, http)
    if not is_numeric_id(cached) then return nil end
    if not url or is_numeric_id(url) or self.verify_ids == false then return tonumber(cached) end
    self.verified_ids = self.verified_ids or {}
    local key = kind .. ":" .. cached .. "\n" .. url
    if self.verified_ids[key] then return tonumber(cached) end
    local ok, data = pcall(self.gql, self, kind == "manga"
        and "query($id:Int!){manga(id:$id){url sourceId}}"
        or "query($id:Int!){chapter(id:$id){url manga{sourceId}}}", { id = tonumber(cached) }, http)
    local node = ok and type(data) == "table" and data[kind]
    if type(node) == "table" and node.url == url
        and tostring(node.sourceId or (node.manga and node.manga.sourceId)) == tostring(source_id) then
        self.verified_ids[key] = true
        return tonumber(cached)
    end
    if not ok then
        -- An unknown id comes back as a GraphQL error ("...wrongly returned a
        -- null value"). When the server could not answer at all, keep the id.
        local e = tostring(data)
        if e:find("HTTPS connection", 1, true) or e:find("timeout", 1, true) or e:find("Incomplete HTTP", 1, true)
            or e:match("HTTP 5%d%d") or e:find("HTTP 429", 1, true) or e:find("HTTP 401", 1, true) then
            error(data, 0)
        end
    end
    log("cached %s id %s no longer matches %s; looking it up again", kind, tostring(cached), url)
    return nil
end

function Suwayomi:resolveManga(source_id, manga, http)
    local url = str(manga.source_url) or str(manga.id)
    local cached = self:_cached_id("manga", manga.suwayomi_id, url, source_id, http)
    if cached then return cached end
    manga.suwayomi_id = nil
    local id = self:findManga(source_id, url, http)
    if not id and is_numeric_id(url) then return tonumber(url) end -- entry from an older plugin version
    if not id then
        log("adding %s to the server", url)
        -- The KomaHon server takes no uploads (its gate refuses them).
        local created, err = false, nil
        if not self.shared then
            created, err = pcall(self.createManga, self, source_id, { { url = url, title = manga.title } },
                manga.source_name, http)
        end
        if created then id = self:findManga(source_id, url, http) end
        if not id and nonempty(manga.title) then
            -- A search makes the server keep a row for every result: the
            -- manga is usually among the results for its own title.
            pcall(self.browse, self, source_id, "SEARCH", 1, manga.title, nil, http)
            id = self:findManga(source_id, url, http)
        end
        if not id then
            error(err or "The server has not seen this manga yet. Find it once in Browse (search its source), "
                .. "then open it again.", 0)
        end
    end
    return id
end

-- Numeric chapter id for a chapter whose id is the Mihon URL.
function Suwayomi:resolveChapter(source_id, chapter, http)
    local url = str(chapter.source_url) or str(chapter.id)
    local cached = self:_cached_id("chapter", chapter.suwayomi_id, url, source_id, http)
    if cached then return cached end
    chapter.suwayomi_id = nil
    local data = self:gql("query($u:String!){chapters(condition:{url:$u}){nodes{id manga{sourceId}}}}",
        { u = assert(url, "chapter URL required") }, http)
    for _, node in ipairs(data.chapters and data.chapters.nodes or {}) do
        if tostring(node.manga and node.manga.sourceId) == tostring(source_id) then return int_id(node.id, "chapter id") end
    end
    if is_numeric_id(url) then return tonumber(url) end
    error(Suwayomi.UNKNOWN_CHAPTER, 0)
end
Suwayomi.UNKNOWN_CHAPTER = "Suwayomi does not know this chapter yet"
Suwayomi.CHAPTER_GONE = "This chapter is no longer on the source. Refresh the manga to get its current chapters."

-- Library-facing copies: id = source URL, numeric id kept as suwayomi_id.
local function url_keyed(item)
    if type(item) == "table" and item.source_url then
        item.suwayomi_id = item.id
        item.id = item.source_url
    end
    return item
end
Suwayomi._url_keyed = url_keyed

---------------------------------------------------------------------------
-- Filters: Suwayomi FilterList <-> CONTRACT.md filters
---------------------------------------------------------------------------

-- GraphQL forbids one alias with different types across fragments, so every
-- `default` gets its own alias (normalised back in normalise_filter).
local FILTER_FIELDS = [[filters{__typename
...on SelectFilter{name selectDefault:default values}
...on SortFilter{name values sortDefault:default{index ascending}}
...on CheckBoxFilter{name checkDefault:default}
...on TriStateFilter{name triDefault:default}
...on TextFilter{name textDefault:default}
...on GroupFilter{name filters{__typename
  ...on CheckBoxFilter{name checkDefault:default}
  ...on TriStateFilter{name triDefault:default}}}}]]

local function normalise_filter(f)
    if type(f) ~= "table" then return f end
    if f.default == nil then
        f.default = f.selectDefault
        if f.default == nil then f.default = f.sortDefault end
        if f.default == nil then f.default = f.checkDefault end
        if f.default == nil then f.default = f.triDefault end
        if f.default == nil then f.default = f.textDefault end
    end
    if type(f.filters) == "table" then
        for _, c in ipairs(f.filters) do normalise_filter(c) end
    end
    return f
end

-- Returns contract filters plus a private `_suwayomi` description per key.
function Suwayomi.mapFilters(list)
    local out = {}
    for i, f in ipairs(list or {}) do
        normalise_filter(f)
        local pos = i - 1
        local key = "f" .. pos
        local t = f.__typename
        if t == "SelectFilter" and type(f.values) == "table" and #f.values > 0 then
            local options = {}
            for j, v in ipairs(f.values) do options[j] = { tostring(v), tostring(j - 1) } end
            out[#out + 1] = { key = key, name = f.name, type = "select", options = options,
                default = (tonumber(f.default) or 0) + 1, _kind = "select", _pos = pos }
        elseif t == "SortFilter" and type(f.values) == "table" and #f.values > 0 then
            local options, default = {}, 1
            local d = type(f.default) == "table" and f.default or nil
            for j, v in ipairs(f.values) do
                options[#options + 1] = { tostring(v) .. " ↓", (j - 1) .. ":desc" }
                if d and d.index == j - 1 and not d.ascending then default = #options end
                options[#options + 1] = { tostring(v) .. " ↑", (j - 1) .. ":asc" }
                if d and d.index == j - 1 and d.ascending then default = #options end
            end
            out[#out + 1] = { key = key, name = f.name, type = "select", options = options,
                default = default, _kind = "sort", _pos = pos }
        elseif t == "CheckBoxFilter" then
            out[#out + 1] = { key = key, name = f.name, type = "select",
                options = { { "No", "false" }, { "Yes", "true" } }, default = f.default and 2 or 1,
                _kind = "checkbox", _pos = pos }
        elseif t == "TriStateFilter" then
            out[#out + 1] = { key = key, name = f.name, type = "select",
                options = { { "Any", "IGNORE" }, { "Include", "INCLUDE" }, { "Exclude", "EXCLUDE" } },
                default = f.default == "INCLUDE" and 2 or f.default == "EXCLUDE" and 3 or 1,
                _kind = "tristate", _pos = pos }
        elseif t == "GroupFilter" and type(f.filters) == "table" then
            local include, exclude = {}, {}
            for j, c in ipairs(f.filters) do
                if c.__typename == "CheckBoxFilter" then
                    include[#include + 1] = { tostring(c.name), tostring(j - 1) }
                elseif c.__typename == "TriStateFilter" then
                    include[#include + 1] = { tostring(c.name), (j - 1) .. "+" }
                    exclude[#exclude + 1] = { "Exclude: " .. tostring(c.name), (j - 1) .. "-" }
                end
            end
            for _, o in ipairs(exclude) do include[#include + 1] = o end
            if #include > 0 then
                out[#out + 1] = { key = key, name = f.name, type = "multi", options = include,
                    _kind = "group", _pos = pos }
            end
        end
        -- Text, Header and Separator filters have no contract equivalent.
    end
    return out
end

-- selection = { f3 = "2", f5 = { "1", "4+" } } --> [FilterChangeInput]
function Suwayomi.filterChanges(mapped, selection)
    if type(selection) ~= "table" then return nil end
    local changes = {}
    for _, f in ipairs(mapped or {}) do
        local v = selection[f.key]
        if v ~= nil then
            if f._kind == "select" and tonumber(v) then
                changes[#changes + 1] = { position = f._pos, selectState = math.floor(tonumber(v)) }
            elseif f._kind == "sort" and type(v) == "string" then
                local idx, dir = v:match("^(%d+):(%a+)$")
                if idx then
                    changes[#changes + 1] = { position = f._pos,
                        sortState = { index = tonumber(idx), ascending = dir == "asc" } }
                end
            elseif f._kind == "checkbox" then
                changes[#changes + 1] = { position = f._pos, checkBoxState = v == true or v == "true" }
            elseif f._kind == "tristate" and (v == "IGNORE" or v == "INCLUDE" or v == "EXCLUDE") then
                changes[#changes + 1] = { position = f._pos, triState = v }
            elseif f._kind == "group" and type(v) == "table" then
                for _, sel in ipairs(v) do
                    local j, mark = tostring(sel):match("^(%d+)([+-]?)$")
                    if j then
                        local child = { position = tonumber(j) }
                        if mark == "" then child.checkBoxState = true
                        else child.triState = mark == "+" and "INCLUDE" or "EXCLUDE" end
                        changes[#changes + 1] = { position = f._pos, groupChange = child }
                    end
                end
            end
        end
    end
    return #changes > 0 and changes or nil
end

function Suwayomi:sourceFilters(source_id, http)
    local data = self:gql("query($id:LongString!){source(id:$id){" .. FILTER_FIELDS .. "}}",
        { id = long_id(source_id) }, http)
    return Suwayomi.mapFilters(data.source and data.source.filters)
end

-- Extension settings (Mihon "source preferences", e.g. MangaDex data saver
-- or image quality). Returns { { position=, type="switch"|"checkbox"|"text"|
-- "list"|"multi", key=, title=, summary=, value=, default=, options={{label,
-- value}...} }... } for visible preferences.
local PREF_FIELDS = [[preferences{__typename
...on SwitchPreference{key title summary visible switchValue:currentValue switchDefault:default}
...on CheckBoxPreference{key title summary visible checkValue:currentValue checkDefault:default}
...on EditTextPreference{key title summary visible textValue:currentValue textDefault:default}
...on ListPreference{key title summary visible entries entryValues listValue:currentValue listDefault:default}
...on MultiSelectListPreference{key title summary visible entries entryValues multiValue:currentValue multiDefault:default}}]]

local PREF_KIND = {
    SwitchPreference = { "switch", "switchValue", "switchDefault", "switchState" },
    CheckBoxPreference = { "checkbox", "checkValue", "checkDefault", "checkBoxState" },
    EditTextPreference = { "text", "textValue", "textDefault", "editTextState" },
    ListPreference = { "list", "listValue", "listDefault", "listState" },
    MultiSelectListPreference = { "multi", "multiValue", "multiDefault", "multiSelectState" },
}

local function map_preferences(list)
    local out = {}
    for i, p in ipairs(list or {}) do
        local kind = PREF_KIND[p.__typename]
        if kind and p.visible ~= false then
            local entry = { position = i - 1, type = kind[1], key = str(p.key), title = str(p.title),
                summary = str(p.summary), default = p[kind[3]] }
            entry.value = p[kind[2]]
            if entry.value == nil then entry.value = entry.default end
            if type(p.entries) == "table" then
                entry.options = {}
                for j, label in ipairs(p.entries) do
                    entry.options[j] = { tostring(label), tostring(p.entryValues and p.entryValues[j] or label) }
                end
            end
            out[#out + 1] = entry
        end
    end
    return out
end
Suwayomi._map_preferences = map_preferences

function Suwayomi:preferences(source_id, http)
    local data = self:gql("query($id:LongString!){source(id:$id){" .. PREF_FIELDS .. "}}",
        { id = long_id(source_id) }, http)
    return map_preferences(data.source and data.source.preferences)
end

-- pref: an entry from preferences() (needs position and type).
function Suwayomi:setPreference(source_id, pref, value, http)
    assert(not self.shared, "Source settings cannot be changed on the " .. Suwayomi.SHARED_NAME)
    local field
    for _, kind in pairs(PREF_KIND) do if kind[1] == pref.type then field = kind[4] end end
    assert(field and tonumber(pref.position), "Unknown Suwayomi preference")
    local change = { position = math.floor(tonumber(pref.position)) }
    if pref.type == "switch" or pref.type == "checkbox" then change[field] = value == true
    elseif pref.type == "multi" then
        assert(type(value) == "table", "Multi-select preference needs a list")
        change[field] = value
    else change[field] = tostring(value) end
    local data = self:gql("mutation($s:LongString!,$c:SourcePreferenceChangeInput!){updateSourcePreference(input:{source:$s,change:$c}){"
        .. PREF_FIELDS .. "}}", { s = long_id(source_id), c = change }, http)
    return map_preferences(data.updateSourcePreference and data.updateSourcePreference.preferences)
end

---------------------------------------------------------------------------
-- Source adapter (CONTRACT.md v2)
---------------------------------------------------------------------------

-- src: an entry from client:sources(). opts.filters: fetch the source's
-- filter list now (one request) so the adapter exposes `filters`.
function Suwayomi:makeSource(src, opts)
    opts = opts or {}
    local client = self
    local sid = long_id(src.id)
    local adapter = {
        id = Suwayomi.ID_PREFIX .. sid,
        name = src.display_name or src.name or ("Suwayomi " .. sid),
        lang = src.lang or "all",
        version = Suwayomi.VERSION,
        nsfw = src.nsfw == true,
        supports_latest = src.supports_latest == true,
        base_url = client.base,
        icon_url = src.icon_url, icon_headers = src.icon_headers,
        description = "Mihon extension " .. tostring(src.extension or src.name)
            .. (src.extension_version and (" " .. src.extension_version) or "") .. " via Suwayomi",
        suwayomi = client, suwayomi_source_id = sid, pkg = src.pkg,
    }
    if opts.filters then
        local ok, mapped = pcall(client.sourceFilters, client, sid)
        if ok then adapter.filters = mapped else log("filters unavailable for %s: %s", sid, tostring(mapped)) end
    end
    function adapter:loadFilters(http)
        self.filters = client:sourceFilters(sid, http)
        return self.filters
    end
    -- Ids handed to the library are the source's own URLs (see "Mihon URLs
    -- <-> Suwayomi ids" above).
    local function listing(result)
        for _, item in ipairs(result.items or {}) do url_keyed(item) end
        return result
    end
    function adapter:popular(http, page)
        return listing(client:browse(sid, "POPULAR", page, nil, nil, http))
    end
    function adapter:latest(http, page)
        return listing(client:browse(sid, "LATEST", page, nil, nil, http))
    end
    function adapter:search(http, query, page, filters)
        local changes = Suwayomi.filterChanges(self.filters, filters)
        if (query == nil or query == "") and not changes then
            return listing(client:browse(sid, "POPULAR", page, nil, nil, http))
        end
        return listing(client:browse(sid, "SEARCH", page, query or "", changes, http))
    end
    function adapter:details(http, manga)
        local mid = client:resolveManga(sid, manga, http)
        manga.suwayomi_id = tostring(mid)
        local d = url_keyed(client:manga(mid, true, http))
        d.id = manga.id
        return d
    end
    function adapter:chapters(http, manga)
        local mid = client:resolveManga(sid, manga, http)
        manga.suwayomi_id = tostring(mid)
        local list = client:chapterList(mid, true, http)
        for _, c in ipairs(list) do url_keyed(c) end
        return list
    end
    -- manga (optional): the chapter's manga. A chapter the server has not
    -- listed yet (the chapter list came from a sync or another server) is
    -- found by having the server read the manga's chapters, once.
    function adapter:pages(http, chapter, manga)
        local found, cid = pcall(client.resolveChapter, client, sid, chapter, http)
        if not found then
            if not (type(manga) == "table" and tostring(cid):find(Suwayomi.UNKNOWN_CHAPTER, 1, true)) then
                error(cid, 0)
            end
            log("chapter %s unknown to the server; reading the manga's chapters", tostring(chapter.id))
            local copy = {}
            for k, v in pairs(manga) do copy[k] = v end
            local mid = client:resolveManga(sid, copy, http)
            client:chapterList(mid, true, http)
            found, cid = pcall(client.resolveChapter, client, sid, chapter, http)
            if not found then
                if tostring(cid):find(Suwayomi.UNKNOWN_CHAPTER, 1, true) then error(Suwayomi.CHAPTER_GONE, 0) end
                error(cid, 0)
            end
        end
        local ok, pages = pcall(client.pageList, client, cid, http)
        if ok then return pages end
        -- A stale cached id (another server, a rebuilt database): look it up by URL.
        if chapter.suwayomi_id and not is_numeric_id(chapter.id) then
            local fresh = client:resolveChapter(sid, { id = chapter.id, source_url = chapter.source_url }, http)
            if fresh ~= cid then return client:pageList(fresh, http) end
        end
        error(pages, 0)
    end
    return adapter
end

-- Adapters for every installed source (optionally filtered by languages).
function Suwayomi:makeSources(langs, http)
    local wanted
    if type(langs) == "table" and #langs > 0 then
        wanted = {}
        for _, l in ipairs(langs) do wanted[l] = true end
        wanted.all = true
    end
    local out = {}
    for _, s in ipairs(self:sources(nil, http)) do
        if not wanted or wanted[s.lang] then out[#out + 1] = self:makeSource(s) end
    end
    return out
end

-- Search several sources; a failing source is reported, not fatal.
-- source_ids: list of Suwayomi source ids (nil = all installed sources).
-- Returns { { source_id=, name=, lang=, items={...}, has_next=, error= }... }
function Suwayomi:globalSearch(query, source_ids, opts, http)
    opts = opts or {}
    local by_id, list = {}, {}
    local all = self:sources(nil, http)
    for _, s in ipairs(all) do by_id[s.id] = s end
    if source_ids then
        for _, id in ipairs(source_ids) do
            id = tostring(id):gsub("^" .. Suwayomi.ID_PREFIX, "")
            list[#list + 1] = by_id[id] or { id = id, name = id, display_name = id, lang = "?" }
        end
    else list = all end
    local results, started = {}, os.time()
    for i, s in ipairs(list) do
        local ok, r = pcall(self.browse, self, s.id, "SEARCH", 1, query or "", nil, http)
        local entry = { source_id = s.id, adapter_id = Suwayomi.ID_PREFIX .. s.id,
            name = s.display_name or s.name, lang = s.lang }
        if ok then entry.items, entry.has_next = r.items, r.has_next
        else entry.items, entry.error = {}, tostring(r) end
        results[#results + 1] = entry
        log("global search [%d/%d] %s: %s (elapsed %ds)", i, #list, tostring(entry.name),
            ok and (#entry.items .. " results") or ("error: " .. entry.error), os.time() - started)
        if opts.on_progress then opts.on_progress(i, #list, entry) end
    end
    return results
end

---------------------------------------------------------------------------
-- Extensions and repositories
---------------------------------------------------------------------------

function Suwayomi:_extension_entry(e)
    local nsfw, warning = nsfw_of(e)
    return {
        pkgName = str(e.pkgName), pkg = str(e.pkgName), name = str(e.name) or str(e.pkgName),
        lang = str(e.lang) or "all", version = str(e.versionName),
        version_code = tonumber(e.versionCodeLong or e.versionCode),
        installed = e.isInstalled == true, has_update = e.hasUpdate == true,
        obsolete = e.isObsolete == true, nsfw = nsfw, content_warning = warning,
        icon_url = self:absolute(e.iconUrl), icon_headers = self:authHeaders(),
        repo = str(e.storeIndexUrl) or str(e.repo),
    }
end

function Suwayomi:_extension_fields()
    if self:schema().stores then
        return "pkgName name lang versionName versionCodeLong isInstalled hasUpdate isObsolete contentWarning iconUrl storeIndexUrl"
    end
    return "pkgName name lang versionName versionCode isInstalled hasUpdate isObsolete isNsfw iconUrl repo"
end

local function sort_extensions(list)
    table.sort(list, function(a, b)
        local ra = a.has_update and 0 or a.installed and 1 or 2
        local rb = b.has_update and 0 or b.installed and 1 or 2
        if ra ~= rb then return ra < rb end
        if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
        return a.pkg < b.pkg
    end)
    return list
end

-- opts.cached = true: list what the server already knows, without
-- re-downloading the repository index.
-- Returns list sorted: updates first, then installed, then available.
function Suwayomi:extensions(opts, http)
    opts = opts or {}
    self:schema(http)
    local rows
    if opts.cached then
        rows = self:gql("{extensions{nodes{" .. self:_extension_fields() .. "}}}", nil, http).extensions.nodes
    else
        rows = self:gql("mutation{fetchExtensions(input:{}){extensions{" .. self:_extension_fields() .. "}}}",
            nil, http).fetchExtensions.extensions
    end
    local out = {}
    for _, e in ipairs(rows or {}) do
        local entry = self:_extension_entry(e)
        if entry.pkg and (self.include_nsfw or not entry.nsfw) then out[#out + 1] = entry end
    end
    return sort_extensions(out)
end

function Suwayomi:_patch_extension(pkg, patch, http)
    assert(type(pkg) == "string" and pkg:match("^[%w_.]+$"), "Invalid extension package name")
    self:schema(http)
    local data = self:gql("mutation($id:String!,$p:UpdateExtensionPatchInput!){updateExtension(input:{id:$id,patch:$p}){extension{"
        .. self:_extension_fields() .. "}}}", { id = pkg, p = patch }, http)
    local e = data.updateExtension and data.updateExtension.extension
    if type(e) ~= "table" then
        -- Uninstalling an extension whose store entry vanished removes the row.
        if patch.uninstall then return nil end
        error("Suwayomi does not know extension " .. pkg .. "; refresh the extension list", 0)
    end
    return self:_extension_entry(e)
end

-- Installing downloads the APK on the server and converts it; can take a while.
function Suwayomi:installExtension(pkg, http)
    log("installing extension %s", tostring(pkg))
    local e = self:_patch_extension(pkg, { install = true }, http)
    assert(e and e.installed, "Suwayomi could not install " .. tostring(pkg))
    return e
end

function Suwayomi:updateExtension(pkg, http)
    log("updating extension %s", tostring(pkg))
    local e = self:_patch_extension(pkg, { update = true }, http)
    assert(e and e.installed, "Suwayomi could not update " .. tostring(pkg))
    return e
end

function Suwayomi:uninstallExtension(pkg, http)
    if self.shared then error("Extensions stay installed on the " .. Suwayomi.SHARED_NAME, 0) end
    log("uninstalling extension %s", tostring(pkg))
    local e = self:_patch_extension(pkg, { uninstall = true }, http)
    assert(not (e and e.installed), "Suwayomi could not uninstall " .. tostring(pkg))
    return true
end

-- Extension updates happen on the server (it also updates its extensions
-- by itself every few hours): reload the repositories' indexes, update
-- every installed extension that has a newer version, and return the fresh
-- lists. One failing extension does not stop the others.
-- Returns { updated = { names }, failed = { "name: why" }, ext =, src = }.
function Suwayomi:updateExtensions(http)
    local updated, failed = {}, {}
    local list = self:extensions(nil, http)
    local pending = {}
    for _, e in ipairs(list) do
        if e.installed and e.has_update then pending[#pending + 1] = e end
    end
    for i, e in ipairs(pending) do
        log("extension update [%d/%d] %s", i, #pending, e.name)
        local ok, err = pcall(self.updateExtension, self, e.pkg, http)
        if ok then updated[#updated + 1] = e.name
        else failed[#failed + 1] = e.name .. ": " .. tostring(err) end
    end
    if #pending > 0 then list = self:extensions({ cached = true }, http) end
    return { updated = updated, failed = failed, ext = list, src = self:sources(nil, http) }
end

local function valid_repo(url)
    return type(url) == "string" and url:match("^https://[%w%-._~:/?#@!$&'()*+,;=%%]+$") ~= nil
end

local function ext_name(s)
    return (tostring(s or ""):lower():gsub("[^%w]", ""))
end

-- Make sure the server runs the extension behind a Mihon source id (a
-- manga synced from a phone whose extension the server lacks). Only an
-- extension with exactly that source's name is tried, and it is removed
-- again when it turns out not to provide that id. Returns the server's
-- source list (for the cache) and the extension installed, if any.
function Suwayomi:installForSource(source_id, source_name, lang, http)
    local sid = long_id(source_id)
    local function has(list)
        for _, s in ipairs(list) do if s.id == sid then return true end end
        return false
    end
    local sources = self:sources(nil, http)
    if has(sources) then return sources, nil end
    local wanted = ext_name(source_name)
    if wanted == "" then
        error("This manga's source is not on the Suwayomi server and its name is unknown", 0)
    end
    local candidates = {}
    for _, e in ipairs(self:extensions(nil, http)) do
        if ext_name(e.name) == wanted and not e.installed then candidates[#candidates + 1] = e end
    end
    -- The source's own language first, then multi-language extensions.
    table.sort(candidates, function(a, b)
        local ra = (a.lang == lang) and 0 or (a.lang == "all") and 1 or 2
        local rb = (b.lang == lang) and 0 or (b.lang == "all") and 1 or 2
        return ra < rb
    end)
    for _, e in ipairs(candidates) do
        self:installExtension(e.pkg, http)
        sources = self:sources(nil, http)
        if has(sources) then return sources, e end
        if not self.shared then
            log("%s does not provide source %s; removing it again", e.pkg, sid)
            pcall(self.uninstallExtension, self, e.pkg, http)
        end
    end
    error("No extension for " .. tostring(source_name) .. " in the Suwayomi server's repositories. "
        .. (self.shared and (Suwayomi.SHARED_NOTE .. "; your own Suwayomi server can use others (Settings → Suwayomi server).")
            or "Add the repository that has it (Browse → Extensions → Extension repos)."), 0)
end

-- The extensions a list of Mihon sources needs that the server does not run
-- yet (after a backup was restored). wanted = { { id =, name =, lang = } }.
-- An extension is matched by the source's name, as installForSource does.
-- Of several with that name (one per language) the one whose language gives
-- exactly this source id wins (Mihon's id is a hash of name, language and
-- version), then the source's language when known, then "all".
-- Returns { install = { { pkg =, name =, lang =, sources = { ids } } },
--           unknown = { { id =, name = } } }  (no extension in the repos).
function Suwayomi:missingExtensions(wanted, http)
    local have = {}
    for _, s in ipairs(self:sources(nil, http)) do have[s.id] = true end
    local need = {}
    for _, w in ipairs(wanted or {}) do
        local id = str(w.id)
        if id and id:match("^%-?%d+$") and not have[id] then need[#need + 1] = { id = id, name = w.name, lang = w.lang } end
    end
    local out = { install = {}, unknown = {} }
    if #need == 0 then return out end
    local by_name, installed_name = {}, {}
    for _, e in ipairs(self:extensions(nil, http)) do
        local key = ext_name(e.name)
        if e.installed then installed_name[key] = true
        else
            by_name[key] = by_name[key] or {}
            table.insert(by_name[key], e)
        end
    end
    local by_pkg = {}
    local Backup = dofile(HERE .. "backup.lua")
    local function rank(e, w)
        if e.lang ~= "all" then
            local ok, id = pcall(Backup.sourceId, tostring(w.name), e.lang, 1)
            if ok and id == w.id then return 0 end
        end
        return (e.lang == w.lang) and 1 or (e.lang == "all") and 2 or 3
    end
    table.sort(need, function(a, b) return a.id < b.id end)
    for _, w in ipairs(need) do
        local key = ext_name(w.name)
        local list = key ~= "" and by_name[key] or nil
        if list then
            table.sort(list, function(a, b)
                local ra, rb = rank(a, w), rank(b, w)
                if ra ~= rb then return ra < rb end
                if a.lang ~= b.lang then return a.lang < b.lang end
                return a.pkg < b.pkg
            end)
            local e = list[1]
            local row = by_pkg[e.pkg]
            if not row then
                row = { pkg = e.pkg, name = e.name, lang = e.lang, sources = {} }
                by_pkg[e.pkg] = row
                out.install[#out.install + 1] = row
            end
            row.sources[#row.sources + 1] = w.id
        elseif key ~= "" and not installed_name[key] then
            -- (An installed extension of that name which lacks this id is
            -- another language of it: nothing more to install by name.)
            out.unknown[#out.unknown + 1] = { id = w.id, name = w.name }
        end
    end
    table.sort(out.install, function(a, b) return a.name:lower() < b.name:lower() end)
    return out
end

-- Returns a list of repository URLs, plus detailed entries
-- { url=, name=, badge=, legacy= } as a second value.
function Suwayomi:repos(http)
    if self:schema(http).stores then
        local data = self:gql("{extensionStores{nodes{indexUrl name badgeLabel isLegacy}}}", nil, http)
        local urls, detail = {}, {}
        for _, s in ipairs(data.extensionStores and data.extensionStores.nodes or {}) do
            urls[#urls + 1] = s.indexUrl
            detail[#detail + 1] = { url = s.indexUrl, name = s.name, badge = s.badgeLabel, legacy = s.isLegacy == true }
        end
        return urls, detail
    end
    local data = self:gql("{settings{extensionRepos}}", nil, http)
    local urls, detail = {}, {}
    for _, u in ipairs(data.settings and data.settings.extensionRepos or {}) do
        urls[#urls + 1] = u
        detail[#detail + 1] = { url = u }
    end
    return urls, detail
end

-- Adds a repository. Modern servers canonicalise the URL (Keiyoushi's
-- index.min.json becomes .../index.pb); the stored URL is returned.
function Suwayomi:addRepo(url, http)
    if self.shared then error(Suwayomi.SHARED_NOTE, 0) end
    assert(valid_repo(url), "Extension repository must be an https:// URL")
    if self:schema(http).stores then
        local data = self:gql("mutation($u:String!){addExtensionStore(input:{indexUrl:$u}){extensionStore{indexUrl name}}}",
            { u = url }, http)
        return data.addExtensionStore.extensionStore.indexUrl
    end
    local urls = self:repos(http)
    for _, u in ipairs(urls) do if u == url then return url end end
    urls[#urls + 1] = url
    self:_set_legacy_repos(urls, http)
    return url
end

function Suwayomi:removeRepo(url, http)
    if self.shared then error(Suwayomi.SHARED_NOTE, 0) end
    if self:schema(http).stores then
        self:gql("mutation($u:String!){removeExtensionStore(input:{indexUrl:$u}){extensionStore{indexUrl}}}",
            { u = url }, http)
        return true
    end
    local keep = {}
    for _, u in ipairs(self:repos(http)) do if u ~= url then keep[#keep + 1] = u end end
    self:_set_legacy_repos(keep, http)
    return true
end

function Suwayomi:_set_legacy_repos(list, http)
    if self.shared then error(Suwayomi.SHARED_NOTE, 0) end
    self:gql("mutation($r:[String!]!){setSettings(input:{settings:{extensionRepos:$r}}){settings{extensionRepos}}}",
        { r = list }, http)
end

-- Make the server's repository list equal `list`. Entries already present
-- (by original or canonical URL) are left alone; others are added; stores
-- not in the list are removed. Returns the resulting URL list.
function Suwayomi:setRepos(list, http)
    if self.shared then error(Suwayomi.SHARED_NOTE, 0) end
    for _, u in ipairs(list) do assert(valid_repo(u), "Extension repository must be an https:// URL: " .. tostring(u)) end
    if not self:schema(http).stores then
        self:_set_legacy_repos(list, http)
        return (self:repos(http))
    end
    local current = self:repos(http)
    local present, keep = {}, {}
    for _, u in ipairs(current) do present[u] = true end
    for _, u in ipairs(list) do
        if present[u] then keep[u] = true
        else
            local canonical = self:addRepo(u, http)
            keep[canonical] = true
            present[canonical] = true
        end
    end
    for _, u in ipairs(current) do
        if not keep[u] then self:removeRepo(u, http) end
    end
    return (self:repos(http))
end

-- The same repository is written in several forms: Mihon keeps legacy
-- repos as `<base>/repo.json` (older Mihon: `<base>/index.min.json` or just
-- `<base>`), modern stores as `<base>/index.pb`; legacy Suwayomi keeps
-- `<base>/index.min.json`, modern Suwayomi its canonical index URL; GitHub
-- `tree/<branch>` links name the same files on raw.githubusercontent.com.
-- Returns a comparable key (no scheme, lower-case host, no index file name,
-- no trailing slash), or nil for something that is not a URL.
local INDEX_FILES = { ["repo.json"] = true, ["index.min.json"] = true, ["index.json"] = true, ["index.pb"] = true }
function Suwayomi.repoBase(url)
    if type(url) ~= "string" then return nil end
    url = url:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[?#].*$", "")
    local host, path = url:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/]+)(.*)$")
    if not host or host == "" then return nil end
    host = host:lower():gsub("^www%.", "")
    path = path:gsub("/+$", "")
    if host == "github.com" then
        local owner, repo, branch, rest = path:match("^/([^/]+)/([^/]+)/tree/([^/]+)(.*)$")
        if owner then host, path = "raw.githubusercontent.com", "/" .. owner .. "/" .. repo .. "/" .. branch .. rest end
    end
    local dir, file = path:match("^(.*)/([^/]+)$")
    if file and INDEX_FILES[file:lower()] then path = dir end
    return host .. path:gsub("/+$", "")
end

-- Repositories of `wanted` ({ {url=, name=}... }) that are not in `urls`
-- (the server's list), compared by repoBase; duplicates inside `wanted`
-- (the same repo in two forms) count once. Non-https URLs are skipped (the
-- server would reject them): returned as the second list.
function Suwayomi.missingRepos(urls, wanted)
    local have = {}
    for _, u in ipairs(urls or {}) do
        local b = Suwayomi.repoBase(u)
        if b then have[b] = true end
    end
    local missing, skipped = {}, {}
    for _, w in ipairs(wanted or {}) do
        local url = type(w) == "table" and w.url or w
        local b = Suwayomi.repoBase(url)
        if b and not have[b] then
            have[b] = true
            if valid_repo(url) then
                missing[#missing + 1] = { url = url, name = type(w) == "table" and nonempty(w.name) or nil, base = b }
            else
                skipped[#skipped + 1] = { url = url, name = type(w) == "table" and nonempty(w.name) or nil, base = b }
            end
        end
    end
    return missing, skipped
end

-- Add the repositories of `wanted` the server does not have yet; existing
-- ones are never removed or reordered. Legacy servers get one setSettings
-- with their list plus the new `<base>/index.min.json` URLs (the format they
-- read); modern servers get addExtensionStore per repo (the backup's URL,
-- then `<base>/index.min.json` if the server refuses that form). Then
-- fetchExtensions, so the new extensions show up. Returns
-- { added = { {url=, name=} }, failed = { {url=, name=, error=} },
--   ext = extensions, src = sources }.
function Suwayomi:addMissingRepos(wanted, http)
    if self.shared then error(Suwayomi.SHARED_NOTE, 0) end
    local missing = Suwayomi.missingRepos((self:repos(http)), wanted)
    local added, failed = {}, {}
    if #missing > 0 then
        if self:schema(http).stores then
            for _, r in ipairs(missing) do
                local ok, err = pcall(self.addRepo, self, r.url, http)
                local fallback = "https://" .. r.base .. "/index.min.json"
                if not ok and fallback ~= r.url then ok, err = pcall(self.addRepo, self, fallback, http) end
                if ok then added[#added + 1] = { url = r.url, name = r.name }
                else failed[#failed + 1] = { url = r.url, name = r.name, error = tostring(err) } end
            end
        else
            local list = {}
            for _, u in ipairs((self:repos(http))) do list[#list + 1] = u end
            for _, r in ipairs(missing) do
                list[#list + 1] = "https://" .. r.base .. "/index.min.json"
                added[#added + 1] = { url = r.url, name = r.name }
            end
            self:_set_legacy_repos(list, http)
        end
    end
    local out = { added = added, failed = failed }
    if #added > 0 then
        out.ext = self:extensions(nil, http) -- fetchExtensions: reads the new repos
        out.src = self:sources(nil, http)
    end
    return out
end

---------------------------------------------------------------------------
-- Library import
---------------------------------------------------------------------------

-- Returns { categories = { {id=, name=, order=, default=} },
--           entries = { { key=, source=, source_name=, manga={Details},
--                         favorite=true, date_added=, categories={names},
--                         unread=, read={[chapter_id]=true}, last_page={...} } } }
-- `key`/`source` follow the library model in CONTRACT.md.
-- opts.chapters = true also returns each manga's chapter list and read state.
function Suwayomi:library(opts, http)
    opts = opts or {}
    local cats = self:gql("{categories{nodes{id name order default}}}", nil, http)
    local categories, cat_name = {}, {}
    for _, c in ipairs(cats.categories and cats.categories.nodes or {}) do
        categories[#categories + 1] = { id = c.id, name = c.name, order = c.order, default = c.default == true }
        cat_name[c.id] = c.name
    end
    table.sort(categories, function(a, b) return (a.order or 0) < (b.order or 0) end)
    local chapter_part = opts.chapters and (" chapters{nodes{" .. CHAPTER_FIELDS .. "}}") or ""
    local data = self:gql("{mangas(condition:{inLibrary:true}){nodes{" .. self:_detailFields(http)
        .. " inLibraryAt unreadCount source{id displayName} categories{nodes{id name}}" .. chapter_part .. "}}}", nil, http)
    local entries = {}
    for _, m in ipairs(data.mangas and data.mangas.nodes or {}) do
        local details = self:_details(m)
        local source_id = str(m.sourceId) or (m.source and str(m.source.id)) or "0"
        local names = {}
        for _, c in ipairs(m.categories and m.categories.nodes or {}) do
            if c.id ~= 0 and c.name ~= "Default" then names[#names + 1] = c.name or cat_name[c.id] end
        end
        local entry = {
            key = Suwayomi.ID_PREFIX .. source_id .. ":" .. details.id,
            source = Suwayomi.ID_PREFIX .. source_id,
            source_name = m.source and m.source.displayName,
            manga = details, favorite = true, date_added = seconds(m.inLibraryAt),
            categories = names, unread = tonumber(m.unreadCount),
        }
        if opts.chapters then
            local list, read, last_page = {}, {}, {}
            for _, c in ipairs(m.chapters and m.chapters.nodes or {}) do
                local ch = self:_chapter(c)
                list[#list + 1] = ch
                if ch.read then read[ch.id] = true end
                if not ch.read and (ch.last_page_read or 0) > 0 then last_page[ch.id] = ch.last_page_read + 1 end
            end
            entry.chapters, entry.read, entry.last_page = sort_chapters(list), read, last_page
        end
        entries[#entries + 1] = entry
    end
    return { categories = categories, entries = entries }
end

return Suwayomi
