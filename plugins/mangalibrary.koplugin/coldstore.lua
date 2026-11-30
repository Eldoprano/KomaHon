-- What the library keeps on disk instead of in memory.
--
-- A Kobo Clara has 248 MiB and every background task is a fork of the whole
-- process, so the library's tables are kept small:
--
--  * entry.mihon: Mihon's own data for the way back (sync, backups). Its
--    large parts (per-chapter metadata, unknown protobuf fields, reading
--    history, the sync fingerprint) are only needed by a sync or a backup.
--    They stay in the manga's library file; the table in memory holds the
--    small fields, and reading a large one loads them from the file ("warm").
--    After the file was written the large parts are dropped again ("cold").
--  * entry.chapters: the chapter list has its own file. An adopted entry
--    does not hold it: reading entry.chapters loads the file, the lists of
--    the manga used last are kept, and a list assigned to entry.chapters is
--    held until it is written.
--
-- The files are what they always were: an older build reads them as is.
local Zip = dofile(debug.getinfo(1, "S").source:sub(2):match("(.*/)") .. "zip.lua")

local Store = {}
Store.__index = Store
Store.MIHON_HEAVY = { chapter_meta = true, unknown_hex = true, history = true, fp = true }
Store.MAX_LISTS = 24 -- chapter lists kept in memory besides the unwritten ones
Store.BURST_LOADS, Store.BURST_SECONDS = 150, 3

-- A file's text in one number: its length and CRC (the text itself was
-- 8.6 MB for 956 manga).
function Store.hash(text)
    return #text * 4294967296 + Zip.crc32(text)
end

local function load_table(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    local fn = text and loadstring(text, path)
    if not fn then return nil end
    setfenv(fn, {})
    local ok, value = pcall(fn)
    if ok and type(value) == "table" then return value, text end
    return nil
end
Store.loadTable = load_table

-- opts.entry_path(key), opts.chapter_path(key): where a manga's files are.
function Store.new(opts)
    local self = setmetatable({
        entry_path = opts.entry_path, chapter_path = opts.chapter_path,
        cold = setmetatable({}, { __mode = "k" }),   -- cold mihon table -> key
        keys = setmetatable({}, { __mode = "k" }),   -- adopted entry -> key
        lists = {}, stamps = {}, count = 0, tick = 0, -- chapter lists read from disk
        unwritten = {},                               -- key -> list assigned, not on disk yet
        gens = {},                                    -- key -> changes when the list does
        loads = 0, seq = 0,
    }, Store)
    self.mihon_mt = { __index = function(t, k)
        if not Store.MIHON_HEAVY[k] then return nil end
        self:warmTable(t)
        return rawget(t, k)
    end }
    self.entry_mt = {
        __index = function(t, k)
            if k ~= "chapters" then return nil end
            return self:chapters(t)
        end,
        __newindex = function(t, k, v)
            if k ~= "chapters" then return rawset(t, k, v) end
            self:setChapters(t, v)
        end,
    }
    return self
end

-- Mihon data ----------------------------------------------------------------
function Store:isCold(entry)
    local mihon = entry and rawget(entry, "mihon")
    return type(mihon) == "table" and self.cold[mihon] ~= nil
end

-- Drop the large parts; the manga's file (just written or just read) has them.
function Store:coolMihon(key, entry)
    local mihon = rawget(entry, "mihon")
    if type(mihon) ~= "table" or self.cold[mihon] then return end
    local any = false
    for field in pairs(Store.MIHON_HEAVY) do
        if rawget(mihon, field) ~= nil then any = true; break end
    end
    if not any or getmetatable(mihon) ~= nil then return end
    for field in pairs(Store.MIHON_HEAVY) do mihon[field] = nil end
    self.cold[mihon] = key
    setmetatable(mihon, self.mihon_mt)
end

function Store:warmTable(mihon)
    local key = self.cold[mihon]
    if not key then return end
    self.cold[mihon] = nil
    setmetatable(mihon, nil)
    local rec = load_table(self.entry_path(key))
    local saved = rec and type(rec.entry) == "table" and rec.entry.mihon
    if type(saved) ~= "table" then return end
    for field in pairs(Store.MIHON_HEAVY) do
        if rawget(mihon, field) == nil then mihon[field] = saved[field] end
    end
end

function Store:warmMihon(entry)
    local mihon = entry and rawget(entry, "mihon")
    if type(mihon) == "table" then self:warmTable(mihon) end
end

-- Chapter lists --------------------------------------------------------------
function Store:keyOf(entry)
    return self.keys[entry]
end

-- The entry's chapter list lives in its file from now on. `list` is the
-- one in memory when it is the file's content (kept among the recent ones).
function Store:adopt(key, entry, list)
    if self.keys[entry] ~= key then
        rawset(entry, "chapters", nil)
        self.keys[entry] = key
        setmetatable(entry, self.entry_mt)
        -- Nothing kept under this key is this table's.
        self:forget(key)
        self.seq = self.seq + 1
        self.gens[key] = self.seq
    end
    if list then self:_remember(key, list) end
end

-- Back to a plain table that holds its list (sync and backups work on
-- plain tables, and a result sent from a background task carries no files).
function Store:release(entry)
    local key = self.keys[entry]
    if not key then return end
    local list = self:chapters(entry)
    self.keys[entry] = nil
    setmetatable(entry, nil)
    rawset(entry, "chapters", list)
end

function Store:_remember(key, list)
    self.tick = self.tick + 1
    if self.lists[key] == nil then self.count = self.count + 1 end
    self.lists[key], self.stamps[key] = list, self.tick
    while self.count > Store.MAX_LISTS and not self.keep_all do
        local victim, oldest
        for k, stamp in pairs(self.stamps) do
            if not oldest or stamp < oldest then victim, oldest = k, stamp end
        end
        if not victim then break end
        self.lists[victim], self.stamps[victim] = nil, nil
        self.count = self.count - 1
    end
end

function Store:chapters(entry)
    local key = self.keys[entry]
    if not key then return rawget(entry, "chapters") end
    local list = self.unwritten[key]
    if list ~= nil then return list or nil end
    list = self.lists[key]
    if list ~= nil then
        self.tick = self.tick + 1
        self.stamps[key] = self.tick
        return list or nil
    end
    -- false: there is no file (asked once, not at every look).
    list = load_table(self.chapter_path(key)) or false
    self.loads = self.loads + 1
    -- A screen that walks every manga's list (sorting by chapter count)
    -- would read every file again at each repaint: after many reads in a
    -- short time the lists stay, until memory is short (dropLists).
    local now = os.time()
    if not self.burst_start or now - self.burst_start > Store.BURST_SECONDS then
        self.burst_start, self.burst = now, 0
    end
    self.burst = self.burst + 1
    if self.burst > Store.BURST_LOADS and not self.quiet then self.keep_all = true end
    self:_remember(key, list)
    return list or nil
end

-- fn() reads lists it does not need again (counting chapters once per
-- manga): those reads never make the lists stay.
function Store:quietly(fn, ...)
    local was = self.quiet
    self.quiet = true
    local ok, a, b = pcall(fn, ...)
    self.quiet = was
    if not ok then error(a, 0) end
    return a, b
end

function Store:setChapters(entry, list)
    local key = self.keys[entry]
    if not key then return rawset(entry, "chapters", list) end
    self.seq = self.seq + 1
    self.gens[key] = self.seq
    if self.lists[key] ~= nil then
        self.lists[key], self.stamps[key] = nil, nil
        self.count = self.count - 1
    end
    -- false: the list was taken away for this session (its file stays, as
    -- it did when the entry held the list itself).
    if list == nil then self.unwritten[key] = false else self.unwritten[key] = list end
end

-- The list assigned since the last write, if any.
function Store:pending(key)
    return self.unwritten[key] or nil
end

-- The pending list is in its file now.
function Store:written(key, list)
    if self.unwritten[key] == list then
        self.unwritten[key] = nil
        self:_remember(key, list)
    end
end

-- A number that changes whenever the manga's chapter list is replaced.
function Store:gen(entry)
    local key = self.keys[entry]
    if key then return self.gens[key] or 0 end
    return rawget(entry, "chapters")
end

function Store:forget(key)
    if self.lists[key] ~= nil then
        self.lists[key], self.stamps[key] = nil, nil
        self.count = self.count - 1
    end
    self.unwritten[key], self.gens[key] = nil, nil
end

-- Free what can be read again (memory.lua).
function Store:dropLists()
    self.lists, self.stamps, self.count = {}, {}, 0
    self.keep_all, self.burst_start = false, nil
end

return Store
