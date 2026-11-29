-- Test helper: writes a "volume" CBZ the way older versions did ("NNN - <label>/NNNN.png"
-- pages, stored). Nothing creates volumes any more; existing ones must still open.
-- Usage: dofile(this)(repo_root, path, { { "Chapter 1", 1 }, { "Chapter 2", 2 } }, image_path)
return function(root, path, members, image_path)
    local Zip = dofile(root .. "/plugins/mangalibrary.koplugin/zip.lua")
    local function le(n, width)
        local bytes = {}
        for i = 1, width do bytes[i], n = string.char(n % 256), math.floor(n / 256) end
        return table.concat(bytes)
    end
    local image = assert(io.open(image_path, "rb")):read("*a")
    local crc = Zip.crc32(image)
    local out, central, position = {}, {}, 0
    for i, member in ipairs(members) do
        for page = 1, member[2] do
            local name = string.format("%03d - %s/%04d.png", i, member[1], page)
            local common = le(0, 2) .. le(0, 2) .. le(0, 2) .. le(33, 2)
                .. le(crc, 4) .. le(#image, 4) .. le(#image, 4) .. le(#name, 2)
            local record = "PK\003\004" .. le(20, 2) .. common .. le(0, 2) .. name .. image
            central[#central + 1] = "PK\001\002" .. le(20, 2) .. le(20, 2) .. common
                .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 2) .. le(0, 4) .. le(position, 4) .. name
            out[#out + 1] = record
            position = position + #record
        end
    end
    local directory = table.concat(central)
    out[#out + 1] = directory
    out[#out + 1] = "PK\005\006" .. le(0, 2) .. le(0, 2) .. le(#central, 2) .. le(#central, 2)
        .. le(#directory, 4) .. le(position, 4) .. le(0, 2)
    local f = assert(io.open(path, "wb"))
    assert(f:write(table.concat(out))); assert(f:close())
    return path
end
