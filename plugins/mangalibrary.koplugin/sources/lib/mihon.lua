-- Helpers for S.mihon: the mapping between a Mihon/Keiyoushi backup entry
-- (source id, SManga.url / SChapter.url, memo) and our (source id, item id).
--
-- Contract of S.mihon (every field but the functions is plain data):
--   name, lang, version_id  Keiyoushi source name / Mihon lang code / versionId;
--                           Mihon's id is md5(lower(name) .. "/" .. lang .. "/" .. version_id).
--   id                      decimal string, only when the extension overrides the id.
--   manga_id(url, ctx)      Mihon SManga.url -> our manga id, or nil.
--   chapter_id(url, ctx)    Mihon SChapter.url -> our chapter id, or nil.
--   manga_url(id, manga, ctx)     our manga id -> Mihon SManga.url.
--   chapter_url(id, chapter, ctx) our chapter id -> Mihon SChapter.url.
--   manga_memo(id, manga) / chapter_memo(id, chapter, ctx)   optional: JSON text
--                           for BackupManga.memo / BackupChapter.memo when the
--                           extension needs one to open the entry.
-- ctx (optional) = { memo = <memo JSON text or decoded table>,
--                    manga_id = <our id of the series, for chapter urls>,
--                    title = <series title, Mangakakalot legacy slugs only> }.
-- manga / chapter (optional) are our stored entries. When they carry
-- `mihon_url` (the url read from a Mihon backup) and it still maps to the same
-- id, it is returned unchanged, so a round trip keeps Mihon's own spelling.
-- The id functions never raise: a url they cannot map returns nil.
local M = {}

--- "/path?query#frag" of an absolute, protocol-relative or relative url.
function M.path(url)
    if type(url) ~= "string" or url == "" then return nil end
    local p = url:match("^%a[%w+.-]*://[^/?#]+(.*)$") or url:match("^//[^/?#]+(.*)$")
    if p then return p == "" and "/" or (p:sub(1, 1) == "/" and p or "/" .. p) end
    return url:sub(1, 1) == "/" and url or nil
end

--- Path without query and fragment.
function M.bare(url)
    local p = M.path(url)
    return p and (p:gsub("[?#].*$", ""))
end

local function decode(memo)
    if type(memo) == "table" then return memo end
    if type(memo) ~= "string" or memo == "" then return nil end
    local ok, json = pcall(require, "dkjson")
    if ok and json then
        local v = json.decode(memo)
        if type(v) == "table" then return v end
    end
    return nil
end

--- A string field of ctx.memo (JSON text or table), or nil.
function M.memo(ctx, key)
    local t = type(ctx) == "table" and decode(ctx.memo)
    local v = t and t[key]
    if type(v) == "number" then v = tostring(v) end
    return type(v) == "string" and v ~= "" and v or nil
end

--- JSON text of a flat table of strings (for *_memo functions).
function M.json(t)
    local ok, json = pcall(require, "dkjson")
    if ok and json then return json.encode(t) end
    local parts = {}
    for k, v in pairs(t) do
        parts[#parts + 1] = string.format("%q:%q", k, v)
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end

--- Wraps a raw spec: defaults, nil-safe id functions, `mihon_url` preservation.
-- spec.chapter_manga(chapter_id) may give the series id a chapter id belongs
-- to, for sources whose Mihon chapter url alone does not name the series.
function M.new(spec)
    local t = {}
    for k, v in pairs(spec) do t[k] = v end
    t.version_id = t.version_id or 1
    local raw = { manga_id = spec.manga_id, chapter_id = spec.chapter_id,
        manga_url = spec.manga_url, chapter_url = spec.chapter_url }
    local function safe(fn, url, ctx)
        if type(url) ~= "string" or url == "" then return nil end
        local ok, v = pcall(fn, url, type(ctx) == "table" and ctx or {})
        if ok and type(v) == "string" and v ~= "" then return v end
        return nil
    end
    t.manga_id = function(url, ctx) return safe(raw.manga_id, url, ctx) end
    t.chapter_id = function(url, ctx) return safe(raw.chapter_id, url, ctx) end
    t.manga_url = function(id, manga, ctx)
        local keep = type(manga) == "table" and manga.mihon_url
        if type(keep) == "string" and t.manga_id(keep, ctx) == id then return keep end
        return raw.manga_url(id, type(manga) == "table" and manga or {}, type(ctx) == "table" and ctx or {})
    end
    t.chapter_url = function(id, chapter, ctx)
        ctx = type(ctx) == "table" and ctx or {}
        local keep = type(chapter) == "table" and chapter.mihon_url
        if type(keep) == "string" then
            local c = { memo = ctx.memo, manga_id = ctx.manga_id or (spec.chapter_manga and spec.chapter_manga(id)) }
            if t.chapter_id(keep, c) == id then return keep end
        end
        return raw.chapter_url(id, type(chapter) == "table" and chapter or {}, ctx)
    end
    return t
end

local function esc(s) return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")) end
M.escape = esc

--- Common shape: manga "<prefix><id><suffix>", chapter "<cprefix><id><csuffix>",
-- ids matched by `mpat` / `cpat` against the bare path (query/fragment dropped).
function M.simple(o)
    return M.new({
        name = o.name, lang = o.lang or "en", version_id = o.version_id, id = o.id,
        manga_id = function(url) return M.bare(url):match("^" .. o.mpat .. "$") end,
        manga_url = function(id) return o.mprefix .. id .. (o.msuffix or "") end,
        chapter_id = function(url) return M.bare(url):match("^" .. o.cpat .. "$") end,
        chapter_url = function(id) return o.cprefix .. id .. (o.csuffix or "") end,
        manga_memo = o.manga_memo, chapter_memo = o.chapter_memo,
    })
end

--- Overlay catalog-file overrides (o.mihon) on a family default spec.
function M.merge(default, overrides)
    local t = {}
    for k, v in pairs(default) do t[k] = v end
    for k, v in pairs(overrides or {}) do t[k] = v end
    return t
end

return M
