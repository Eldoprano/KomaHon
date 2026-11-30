-- Test helper: plain stub sources, for tests that need a source that loads
-- (every real source is a Mihon extension on a Suwayomi server).
--   local Fake = dofile(root .. "/tools/manga-tests/fakesources.lua")
--   Fake.install(app, "stub")          -- app.sources.stub, kept across app:loadSources()
-- A stub lists two manga with three chapters of two pages each (example.org
-- urls; nothing is fetched unless the test's http does it).
local Fake = {}

function Fake.new(id, name)
    local S = { id = id, name = name or ("Stub " .. id), lang = "en", version = 1, nsfw = false,
        supports_latest = true, base_url = "https://example.org" }
    local function items()
        return { items = {
            { id = "one", title = "Stub One", url = "https://example.org/one", cover_url = "https://example.org/one.jpg" },
            { id = "two", title = "Stub Two", url = "https://example.org/two", cover_url = "https://example.org/two.jpg" },
        }, has_next = false }
    end
    function S:popular() return items() end
    function S:latest() return items() end
    function S:search() return items() end
    function S:details(_, manga)
        return { title = manga.title or "Stub", description = "A stub manga.", status = "ongoing", genres = { "Test" } }
    end
    function S:chapters()
        return { { id = "c3", number = 3, title = "Chapter 3" }, { id = "c2", number = 2, title = "Chapter 2" },
            { id = "c1", number = 1, title = "Chapter 1" } }
    end
    function S:pages(_, chapter)
        return { { url = "https://example.org/" .. tostring(chapter.id) .. "/1.jpg" },
            { url = "https://example.org/" .. tostring(chapter.id) .. "/2.jpg" } }
    end
    return S
end

--- Registers stubs with these ids in `app`, again after every app:loadSources().
function Fake.install(app, ...)
    local stubs = {}
    for _, id in ipairs({ ... }) do stubs[#stubs + 1] = Fake.new(id) end
    local real = app.loadSources
    app.loadSources = function(self)
        real(self)
        for _, s in ipairs(stubs) do self:registerSource(s, "test") end
    end
    app:loadSources()
    return unpack(stubs)
end

return Fake
