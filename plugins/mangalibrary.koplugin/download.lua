-- Standalone chapter download with verified page checkpoints and atomic CBZs.
local lfs_ok, lfs = pcall(require, "libs/libkoreader-lfs")
if not lfs_ok then lfs = require("lfs") end
local module_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*[/\\])") or "./"
local Zip = dofile(module_dir .. "zip.lua")
local LibraryFile = dofile(module_dir .. "libraryfile.lua")
local DirectHosts = dofile(module_dir .. "directhosts.lua")
local Download = {
    MAX_PAGES = 1000,
    MAX_PAGE_BYTES = 32 * 1024 * 1024,
    MAX_CHAPTER_BYTES = 512 * 1024 * 1024,
    MAX_SECONDS = 30 * 60,
    -- Pages straight from the source's site: seconds per try. A site that
    -- fails twice in a row while the server has the page is left alone
    -- (DirectHosts): for this chapter, or, with the list the app sets here,
    -- for every chapter of the next hours.
    DIRECT_TIMEOUT = 20,
    direct_hosts = nil,
    -- Room always left on the storage (settings, KOReader's own files). A
    -- download stops before it would take the last of it.
    RESERVE_BYTES = 50 * 1024 * 1024,
}
local function hash(value) return string.format("%08x", Zip.crc32(value)) end

-- Free bytes on the storage holding path, or nil when that is unknown
-- (unknown never stops a download).
local storage_module
function Download.free_space(path)
    if storage_module == nil then
        local ok, Storage = pcall(dofile, module_dir .. "storage.lua")
        storage_module = ok and type(Storage) == "table" and Storage or false
    end
    if not storage_module then return nil end
    local got, space = pcall(storage_module.space, path)
    return got and space and tonumber(space.free) or nil
end

-- Errors that mean the storage is full: the system's own (ENOSPC, errno 28)
-- and the one raised below.
Download.STORAGE_FULL = "Storage is full"
function Download.isStorageFull(err)
    local text = tostring(err or ""):lower()
    return text:find("storage is full", 1, true) ~= nil or text:find("no space left", 1, true) ~= nil
        or text:find("enospc", 1, true) ~= nil or text:find("disk full", 1, true) ~= nil
end
function Download.fullMessage(free)
    if not free then return Download.STORAGE_FULL end
    return string.format("%s (%d MB free)", Download.STORAGE_FULL, math.floor(free / 1024 ^ 2))
end
-- Raises the "storage is full" error when less than `need` bytes beyond the
-- reserve are free.
local function ensure_room(root, need)
    local free = Download.free_space(root)
    if free and free < Download.RESERVE_BYTES + (need or 0) then
        error(Download.fullMessage(free), 0)
    end
end
local function component(title, identity)
    local slug = tostring(title or "Untitled"):gsub("[^%w%-_ ]", "_"):gsub(" +", " "):sub(1, 64)
    slug = slug:gsub("^ +", ""):gsub(" +$", "")
    if slug == "" then slug = "Untitled" end
    return slug .. "-" .. hash(identity) .. hash(identity:reverse() .. "mangalibrary")
end
local function mkdirs(path)
    assert(type(path) == "string" and path ~= "" and not path:find("%z"), "Invalid library folder")
    local current = path:sub(1, 1) == "/" and "/" or ""
    for part in path:gmatch("[^/]+") do
        assert(part ~= "..", "Parent-directory segments are not allowed in the library folder")
        if part ~= "." then
            current = current .. ((current == "" or current == "/") and "" or "/") .. part
            local attr = lfs.symlinkattributes(current)
            if attr then
                assert(attr.mode == "directory", "Library path is not a directory: " .. current)
            else
                local ok, err = lfs.mkdir(current)
                assert(ok, "Cannot create library folder: " .. tostring(err))
            end
        end
    end
end
local function read_small(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data = file:read(4096)
    file:close()
    return data
end
local function atomic_text(path, text)
    local file = assert(io.open(path .. ".part", "wb"))
    local ok, err = file:write(text)
    local closed, close_err = file:close()
    assert(ok, err)
    assert(closed, close_err)
    assert(os.rename(path .. ".part", path))
end
local function image_type(path, max_bytes)
    local file = assert(io.open(path, "rb"))
    local head = file:read(32) or ""
    local size = file:seek("end")
    if not size or size > max_bytes or size < 8 then
        file:close()
        error("Image is empty, incomplete, or exceeds the 32 MiB limit", 0)
    end
    file:seek("end", -math.min(size, 16))
    local tail = file:read("*a") or ""
    file:close()
    if head:sub(1, 3) == "\255\216\255" and tail:sub(-2) == "\255\217" then return "jpg" end
    if head:sub(1, 8) == "\137PNG\013\010\026\010"
        and tail:sub(-12) == "\000\000\000\000IEND\174\066\096\130" then return "png" end
    if (head:sub(1, 6) == "GIF87a" or head:sub(1, 6) == "GIF89a") and tail:sub(-1) == ";" then return "gif" end
    if head:sub(1, 4) == "RIFF" and head:sub(9, 12) == "WEBP" then
        local a, b, c, d = head:byte(5, 8)
        if a + b * 256 + c * 65536 + d * 16777216 + 8 == size then return "webp" end
    end
    error("Incomplete or unsupported image (JPEG, PNG, GIF or WebP required; AVIF is unsupported)", 0)
end
-- crash.log keeps only so much (and "Send logs" sends its last 512 KB), so
-- per-page lines are thinned: start, end, every 20th page, and anything
-- that sounds like a problem.
local function worth_logging(done, total, message)
    if done <= 0 or done >= total or done % 20 == 0 then return true end
    local m = tostring(message):lower()
    return m:find("fail") or m:find("error") or m:find("retry") or m:find("skip") or m:find("cancel")
        or m:find("missing") or m:find("invalid") or m:find("could not") or m:find("limit")
end
local function log_line(message)
    io.stdout:write("[mangalibrary] " .. tostring(message) .. "\n")
    io.stdout:flush()
end
local function signal(callback, done, total, message)
    if worth_logging(done, total, message) then
        io.stdout:write(string.format("[mangalibrary %d/%d] %s\n", done, total, message))
        io.stdout:flush()
    end
    if callback and callback(done, total, message) == false then error("Download cancelled; completed pages are saved", 0) end
end
-- Where a chapter's CBZ goes and where its pages are checkpointed while it
-- downloads (pages are files 0001, 0002, ... each with a .ok checkpoint).
function Download.paths(root, source_id, manga, chapter)
    assert(manga.id and chapter.id and source_id, "Source, manga and chapter identifiers are required")
    root = (root or "/mnt/onboard/Manga"):gsub("/+$", "")
    assert(root ~= "", "Choose a dedicated manga folder")
    local manga_key = tostring(source_id) .. "\n" .. tostring(manga.id)
    local chapter_key = manga_key .. "\n" .. tostring(chapter.id)
    -- Keep older in-progress downloads resumable at their original path.
    local legacy_folder = root .. "/" .. component(manga.title, manga_key)
    local legacy_basename = component(chapter.title or ("Chapter " .. tostring(chapter.number or chapter.id)), chapter_key)
    local legacy_final = legacy_folder .. "/" .. legacy_basename .. ".cbz"
    local legacy_working = legacy_folder .. "/." .. legacy_basename .. ".pages"
    if lfs.attributes(legacy_final, "mode") == "file"
        or lfs.attributes(legacy_working, "mode") == "directory" then
        return legacy_final, legacy_folder, legacy_working
    end
    local final, folder = LibraryFile.plan(root, source_id, manga, chapter)
    local basename = final:match("/([^/]+)%.cbz$")
    return final, folder, folder .. "/." .. basename .. ".pages"
end

Download.image_type = image_type

-- The page to fetch next while the reader is on page `want`: that page, the
-- next, the previous, then forward, then what is left before. nil = all done.
function Download.nextPage(done, total, want)
    for _, n in ipairs({ want, want + 1, want - 1 }) do
        if n >= 1 and n <= total and not done[n] then return n end
    end
    for n = want + 2, total do if not done[n] then return n end end
    for n = 1, total do if not done[n] then return n end end
end

function Download.run(http, source_id, manga, chapter, pages, root, progress_cb, start_page)
    local started = os.time()
    local function guard()
        assert(os.time() - started < Download.MAX_SECONDS,
            "Download reached the 30-minute limit; completed pages are saved")
    end
    assert(type(pages) == "table" and #pages > 0, "The chapter has no pages")
    assert(#pages <= Download.MAX_PAGES, "Chapter exceeds the 1000-page limit")
    local final, _, working = Download.paths(root, source_id, manga, chapter)
    if lfs.attributes(final, "mode") == "file" then return final end
    ensure_room(final:match("^(.*)/[^/]+$"))
    local made, mkdir_err = pcall(mkdirs, working)
    if not made then
        if Download.isStorageFull(mkdir_err) then error(Download.fullMessage(Download.free_space(working)), 0) end
        error(mkdir_err, 0)
    end
    -- What a full storage leaves behind is cleared at once: unfinished files
    -- (.part) and a page without its checkpoint. Verified pages stay, so the
    -- chapter resumes once there is room again.
    local function storage_full(err, page_path)
        if page_path then
            os.remove(page_path .. ".part")
            os.remove(page_path .. ".ok.part")
            if not read_small(page_path .. ".ok") then os.remove(page_path) end
        end
        os.remove(final .. ".part")
        local free = Download.free_space(working)
        if Download.isStorageFull(err) or (free and free < Download.RESERVE_BYTES) then
            error(Download.fullMessage(free), 0)
        end
    end
    local entries, total_bytes = {}, 0
    -- Pages come in order, except for a chapter read online: it has a page
    -- the reader is on (start_page when it opens, then Stream writes the
    -- page it turned to into .want). That page comes first, then the next,
    -- then the one before it (so a turn back is ready), then the ones after,
    -- and last whatever is left before it.
    local done, done_count = {}, 0
    local direct_hosts, direct_pages = Download.direct_hosts or DirectHosts.new(), 0
    local want_path = working .. "/.want"
    start_page = tonumber(start_page)
    if start_page and start_page >= 1 and start_page <= #pages and not read_small(want_path) then
        pcall(atomic_text, want_path, tostring(math.floor(start_page)) .. "\n")
    end
    local function next_index()
        local want = tonumber((read_small(want_path) or ""):match("%d+"))
        if not want or want < 1 or want > #pages then
            for n = 1, #pages do if not done[n] then return n end end
            return nil
        end
        return Download.nextPage(done, #pages, want)
    end
    while true do
        local i = next_index()
        if not i then break end
        local page = pages[i]
        guard()
        assert(type(page) == "table" and type(page.url) == "string" and page.url ~= "", "Invalid chapter page")
        signal(progress_cb, done_count, #pages, "Checking page " .. i)
        local path = working .. "/" .. string.format("%04d", i)
        local checkpoint = read_small(path .. ".ok")
        -- What the saved page is checked against. A source whose image
        -- addresses change between requests (MangaDex hands out a new
        -- server each time) names the page with `key`; otherwise every
        -- resume would download all pages again.
        local stable = type(page.key) == "string" and page.key ~= "" and ("key:" .. page.key) or page.url
        local identity = hash(stable) .. hash(stable:reverse())
        local saved_id, saved_size, saved_crc = (checkpoint or ""):match("^(%x+)\n(%d+)\n(%d+)\n$")
        local size, crc, extension
        local valid = false
        if saved_id == identity then
            valid = pcall(function()
                extension = image_type(path, Download.MAX_PAGE_BYTES)
                size, crc = Zip.fingerprint(path, Download.MAX_PAGE_BYTES, guard)
                assert(size == tonumber(saved_size) and crc == tonumber(saved_crc))
            end)
        end
        if not valid then
            guard()
            ensure_room(working)
            signal(progress_cb, done_count, #pages, "Downloading page " .. i)
            os.remove(path .. ".ok")
            os.remove(path .. ".part")
            local ok, err = pcall(function()
                -- The image straight from the source's site first (page.direct,
                -- one quick try), then the server, then any mirrors.
                local tries = {}
                local direct = type(page.direct) == "table" and page.direct
                local direct_url = direct and type(direct.url) == "string" and direct.url:match("^https://[^/]+") and direct.url
                if direct_url and not direct_hosts:refuses("page", direct_url) then
                    tries[#tries + 1] = { url = direct_url, headers = direct.headers, direct = true }
                end
                local direct_error
                tries[#tries + 1] = { url = page.url, headers = page.headers }
                for _, u in ipairs(type(page.fallback_urls) == "table" and page.fallback_urls or {}) do
                    if type(u) == "string" and u:match("^https?://") then tries[#tries + 1] = { url = u, headers = page.headers } end
                end
                local last_err
                for attempt, try in ipairs(tries) do
                    os.remove(path .. ".part")
                    local got, why = pcall(function()
                        http:download(try.url, path .. ".part", try.headers, Download.MAX_PAGE_BYTES,
                            function(next_attempt, max_attempts, delay, reason)
                                guard()
                                signal(progress_cb, done_count, #pages,
                                    string.format("Page %d: retry %d/%d in %ds (%s)",
                                        i, next_attempt, max_attempts, delay, tostring(reason)))
                            end, try.direct and { attempts = 1, timeout = Download.DIRECT_TIMEOUT }
                                or { allow_http = page.allow_http == true })
                        guard()
                        extension = image_type(path .. ".part", Download.MAX_PAGE_BYTES)
                    end)
                    if got then
                        last_err = nil
                        if try.direct then
                            direct_pages = direct_pages + 1
                            direct_hosts:worked("page", direct_url)
                        elseif direct_error and direct_hosts:failed("page", direct_url) then
                            -- The server had the page, so it was the site, not the network.
                            log_line(string.format("%s refused direct downloads (%s); using the server",
                                tostring(DirectHosts.site(direct_url)), tostring(direct_error)))
                        end
                        break
                    end
                    last_err = why
                    if try.direct then
                        -- Cancelling stops here too; anything else falls back to the server.
                        if tostring(why):find("cancel", 1, true) then error(why, 0) end
                        direct_error = why
                    elseif attempt < #tries then
                        signal(progress_cb, done_count, #pages, string.format("Page %d: trying mirror %d", i, attempt + 1))
                    end
                end
                if last_err then error(last_err, 0) end
                size, crc = Zip.fingerprint(path .. ".part", Download.MAX_PAGE_BYTES, guard)
                assert(total_bytes + size <= Download.MAX_CHAPTER_BYTES, "Chapter exceeds the 512 MiB limit")
                assert(os.rename(path .. ".part", path))
                atomic_text(path .. ".ok", identity .. "\n" .. size .. "\n" .. string.format("%.0f", crc) .. "\n")
            end)
            if not ok then
                storage_full(err, path)
                error("Page " .. i .. ": " .. tostring(err) .. "; completed pages are saved", 0)
            end
        end
        total_bytes = total_bytes + size
        assert(total_bytes <= Download.MAX_CHAPTER_BYTES, "Chapter exceeds the 512 MiB limit")
        entries[i] = {
            path = path, name = string.format("%04d.%s", i, extension),
            size = size, crc = crc, max_bytes = Download.MAX_PAGE_BYTES,
        }
        done[i], done_count = true, done_count + 1
        signal(progress_cb, done_count, #pages, valid and "Resumed verified page" or "Page saved")
    end
    -- The archive is a second copy of the pages until they are removed.
    ensure_room(working, total_bytes)
    local ok, err = pcall(function()
        Zip.write(final .. ".part", entries, function(done, total)
            signal(progress_cb, done, total, "Creating CBZ")
        end, guard)
        assert(os.rename(final .. ".part", final))
    end)
    if not ok then
        storage_full(err)
        error(tostring(err) .. "; completed pages are saved", 0)
    end
    -- Keep checkpoints through cancellation/errors; remove only after publication.
    for _, entry in ipairs(entries) do
        os.remove(entry.path)
        os.remove(entry.path .. ".ok")
    end
    os.remove(want_path)
    lfs.rmdir(working)
    if direct_pages > 0 then log_line(string.format("%d of %d pages came from the source's site", direct_pages, #pages)) end
    signal(nil, #pages, #pages, "Saved " .. final)
    return final
end
return Download
