-- Which sites refuse downloads straight from the reader.
--
-- Pages and covers are downloaded from the source's own site first and from
-- the server only when that fails (see download.lua and covercache.lua). A
-- site that refuses this reader (its network is blocked there, the site
-- wants a browser) refuses every time, so after GIVE_UP failures in a row
-- it is left alone for FORGET_SECONDS and everything from it comes from the
-- server at once. The list is a small file, because downloads run in
-- separate processes; without a file it is kept in memory only.
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end

local DirectHosts = {}
DirectHosts.__index = DirectHosts
DirectHosts.GIVE_UP = 2
DirectHosts.FORGET_SECONDS = 3 * 3600

-- The site of an address: its host without the server part in front, so the
-- image servers of one site (i1.example.net, i2.example.net) count together.
function DirectHosts.site(url)
    local host = type(url) == "string" and url:match("^https?://([^/:?#]+)")
    if not host then return nil end
    host = host:lower()
    if host:match("^[%d.]+$") or host:find(":", 1, true) then return host end
    local labels = {}
    for label in host:gmatch("[^.]+") do labels[#labels + 1] = label end
    local keep = 2
    -- example.co.uk: a short second-level name under a country code.
    if #labels >= 3 and #labels[#labels] == 2 and #labels[#labels - 1] <= 3 then keep = 3 end
    return table.concat(labels, ".", math.max(1, #labels - keep + 1))
end

-- path: the file the list is kept in (nil: memory only).
function DirectHosts.new(path)
    return setmetatable({ path = path, fails = {}, refusing = {}, stamp = nil }, DirectHosts)
end

function DirectHosts:_load()
    if not self.path then return end
    local attr = lfs.attributes(self.path)
    local stamp = attr and (tostring(attr.modification) .. ":" .. tostring(attr.size)) or "none"
    if stamp == self.stamp then return end
    self.stamp = stamp
    local file = attr and io.open(self.path, "r")
    if not file then return end
    for line in file:lines() do
        local till, key = line:match("^(%d+)\t(%S+)$")
        till = tonumber(till)
        if till and (self.refusing[key] or 0) < till then self.refusing[key] = till end
    end
    file:close()
end

function DirectHosts:_save()
    if not self.path then return end
    local now, lines = os.time(), {}
    for key, till in pairs(self.refusing) do
        if till > now then lines[#lines + 1] = string.format("%d\t%s", till, key) end
    end
    table.sort(lines)
    local tmp = self.path .. ".part"
    local file = io.open(tmp, "w")
    if not file then return end
    file:write(table.concat(lines, "\n"), #lines > 0 and "\n" or "")
    file:close()
    if not os.rename(tmp, self.path) then os.remove(tmp) end
    self.stamp = nil
end

local function key_of(kind, url)
    local site = DirectHosts.site(url)
    return site and (tostring(kind) .. ":" .. site)
end

-- kind: "page" or "cover" (a site may serve covers in a format the reader
-- cannot use and its pages in one it can). True: do not try this site now.
function DirectHosts:refuses(kind, url)
    local key = key_of(kind, url)
    if not key then return true end
    self:_load()
    local till = self.refusing[key]
    if till and till <= os.time() then self.refusing[key], till = nil, nil end
    return till ~= nil
end

-- A download from the site failed although the same file then came from the
-- server (so the network works). True when the site is given up on now.
function DirectHosts:failed(kind, url)
    local key = key_of(kind, url)
    if not key then return false end
    self.fails[key] = (self.fails[key] or 0) + 1
    if self.fails[key] < DirectHosts.GIVE_UP then return false end
    self.fails[key] = 0
    self:_load() -- keep what other processes wrote meanwhile
    self.refusing[key] = os.time() + DirectHosts.FORGET_SECONDS
    self:_save()
    return true
end

function DirectHosts:worked(kind, url)
    local key = key_of(kind, url)
    if key then self.fails[key] = 0 end
end

return DirectHosts
