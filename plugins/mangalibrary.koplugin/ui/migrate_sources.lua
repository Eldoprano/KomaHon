-- Migrate: which sources to search for the new home of a manga. The choice is
-- remembered (pref "migrate_sources", source id -> true/false); a source never
-- chosen yet is on when it has the language of the manga's current source.
-- Opened with { entry =, on_search = function(set of source ids) }.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)")
local Options = dofile(HERE .. "options.lua")
local Browse = dofile(HERE .. "browse.lua")

local function lang_of(app, entry)
    local source = app.sources[entry.source]
    return source and source.lang
        or (app:goneSourceInfo(entry.source, entry) or {}).lang or (entry.manga or {}).lang
end

-- Sources offered: not the old one, 18+ ones only when shown elsewhere.
local function candidates(app, entry)
    local list = {}
    for _, source in ipairs(app:sourceList()) do
        if source.id ~= entry.source and (app:pref("show_nsfw") or not source.nsfw) then list[#list + 1] = source end
    end
    return list
end

local function is_on(self, source)
    local choice = self.choices[source.id]
    if choice ~= nil then return choice end
    return self.lang ~= nil and (source.lang or "en") == self.lang
end

Options.KINDS.migrate_sources = function(self, app)
    self.choices = self.choices or (app:pref("migrate_sources") or {})
    if self.lang == nil then self.lang = lang_of(app, self.entry) or false end
    local list = candidates(app, self.entry)
    local rows, on, last_lang = {}, 0, nil
    for _, source in ipairs(list) do
        local lang = source.lang or "en"
        if lang ~= last_lang then
            rows[#rows + 1] = { header = Browse.LANG[lang] or lang }
            last_lang = lang
        end
        if is_on(self, source) then on = on + 1 end
        rows[#rows + 1] = { title = source.name, check = function() return is_on(self, source) end,
            cb = function() self.choices[source.id] = not is_on(self, source) end }
    end
    if #list == 0 then rows[1] = { header = "No other source installed" } end
    self.footer = {
        { label = on == #list and "None" or "All", cb = function()
            for _, source in ipairs(list) do self.choices[source.id] = on ~= #list end
            self:refresh()
        end },
        { label = on == 0 and "Search" or ("Search " .. on), style = "filled", cb = function() self:search(list) end },
    }
    return "Search in", rows
end

local Picker = Options:extend{ name = "mangalibrary_migrate_sources", kind = "migrate_sources" }

function Picker:search(list)
    local app = self.app
    local set = {}
    for _, source in ipairs(list) do
        self.choices[source.id] = is_on(self, source)
        if self.choices[source.id] then set[source.id] = true end
    end
    if next(set) == nil then return app:toast("Pick at least one source") end
    app:setPref("migrate_sources", self.choices)
    self.on_search(set)
end

return Picker
