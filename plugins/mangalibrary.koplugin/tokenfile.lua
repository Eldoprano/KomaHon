-- Read a copied AniList JWT without showing its value on the e-ink keyboard.
local TokenFile = {}

function TokenFile.load(path)
    local file = assert(io.open(path, "rb"), "Token file not found")
    local value = file:read(8193) or ""
    file:close()
    assert(#value <= 8192, "AniList token file is too large")
    local token = value:match("^%s*(.-)%s*$")
    assert(#token >= 20 and #token <= 8192 and token:match("^[%w_%-%.]+$")
        and token:find(".", 1, true), "Token file must contain only the AniList access token")
    return token
end

return TokenFile
