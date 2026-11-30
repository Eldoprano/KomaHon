-- A phone's Mihon data as SyncYomi holds it, in the shape a real one has:
-- next to the library it carries manga that were only opened (outside the
-- library, no chapter read to the end, a page position and a history
-- record) and a few with nothing at all. All of it is made up.
--   return function(modified_at) -> { opened = {...}, bare = {...}, sources = {...} }
-- `opened` and `bare` are BackupManga lists, `sources` BackupSource entries.
local SOURCES = {
    { id = "3122156392225024195", name = "Example Scans" },
    { id = "5541298675413264021", name = "Sample Toons" },
}

local function chapters(slug, n, modified_at, page)
    local list = {}
    for i = 1, n do
        list[i] = { url = "/series/" .. slug .. "/chapter-" .. i .. "/", name = "Chapter " .. i,
            chapterNumber = i, sourceOrder = n - i, dateUpload = "1750000000000",
            read = false, lastPageRead = (i == 1 and page) or 0,
            version = 1, lastModifiedAt = modified_at }
    end
    return list
end

return function(modified_at)
    local out = { opened = {}, bare = {}, sources = {} }
    for _, s in ipairs(SOURCES) do out.sources[#out.sources + 1] = { sourceId = s.id, name = s.name } end
    for i = 1, 20 do
        local s = SOURCES[i % 2 + 1]
        local slug = "opened-" .. i
        out.opened[i] = {
            source = s.id, url = "/series/" .. slug .. "/", title = "Opened " .. i,
            author = "Author " .. i, description = "Synthetic entry " .. i, genre = { "Drama", "Comedy" },
            status = 1, thumbnailUrl = "https://covers.example.org/" .. slug .. ".jpg",
            dateAdded = "0", favorite = false, viewer_flags = 0,
            chapters = chapters(slug, 3, modified_at, 4),
            history = { { url = "/series/" .. slug .. "/chapter-1/",
                lastRead = tostring(modified_at - 5000) .. "000", readDuration = "90000" } },
            categories = {}, tracking = {},
            version = i, lastModifiedAt = modified_at,
        }
    end
    for i = 1, 2 do
        local slug = "bare-" .. i
        out.bare[i] = {
            source = SOURCES[1].id, url = "/series/" .. slug .. "/", title = "Bare " .. i,
            status = 1, dateAdded = "0", favorite = false,
            chapters = chapters(slug, 2, modified_at, 0), history = {}, categories = {}, tracking = {},
            version = 1, lastModifiedAt = modified_at,
        }
    end
    return out
end
