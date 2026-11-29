-- Small HTML helpers shared by the native source adapters.
-- Wraps KOReader's bundled `htmlparser` (CSS-like selectors) and adds the
-- pieces every scraper needs: script/comment stripping, entity decoding, text
-- extraction, lazy-image attributes, URL resolution, browser-challenge
-- detection and small pattern helpers. Pure Lua, no UI, no globals.
local H = {}

local htmlparser
local function parser()
    if not htmlparser then htmlparser = require("htmlparser") end
    return htmlparser
end

local utf8char = function(cp)
    cp = tonumber(cp)
    if not cp or cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return "" end
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000),
            0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end
H.utf8char = utf8char

local NAMED = {
    amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ", ndash = "–",
    mdash = "—", hellip = "…", lsquo = "‘", rsquo = "’", ldquo = "“", rdquo = "”",
    laquo = "«", raquo = "»", copy = "©", reg = "®", trade = "™", middot = "·",
    bull = "•", deg = "°", times = "×", eacute = "é", egrave = "è", aacute = "á",
    agrave = "à", iacute = "í", oacute = "ó", uacute = "ú", ntilde = "ñ", ccedil = "ç",
    uuml = "ü", ouml = "ö", auml = "ä", szlig = "ß", Eacute = "É", hearts = "♥", star = "☆",
}

-- Decode HTML character references (&amp; &#39; &#x27; &eacute;). Unknown
-- named entities are kept verbatim.
function H.decode(s)
    if not s then return nil end
    s = tostring(s)
    if not s:find("&", 1, true) then return s end
    return (s:gsub("&(#?[xX]?)(%w+)(;?)", function(kind, name, semi)
        if kind == "#" then
            local n = tonumber(name)
            return n and utf8char(n) or nil
        elseif kind == "#x" or kind == "#X" then
            local n = tonumber(name, 16)
            return n and utf8char(n) or nil
        elseif kind == "" then
            -- Without ";" only the XML basics decode, so "?a=1&times=2" in an
            -- attribute stays a URL.
            if semi == ";" or name == "amp" or name == "quot" or name == "lt" or name == "gt" then
                return NAMED[name]
            end
        end
    end))
end

function H.trim(s)
    if not s then return nil end
    return (tostring(s):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Visible text of an HTML fragment: tags removed, entities decoded,
-- whitespace collapsed. `keep_lines` keeps <br>/<p> as newlines.
function H.clean(s, keep_lines)
    if not s then return "" end
    s = tostring(s)
    if keep_lines then
        s = s:gsub("<[Bb][Rr]%s*/?>", "\n"):gsub("</[Pp]>", "\n"):gsub("</[Dd][Ii][Vv]>", "\n")
    end
    s = s:gsub("<[^>]*>", " ")
    s = H.decode(s)
    s = s:gsub("\194\160", " ") -- NBSP
    if keep_lines then
        s = s:gsub("[ \t\r\f\v]+", " "):gsub(" *\n *", "\n"):gsub("\n\n\n+", "\n\n")
    else
        s = s:gsub("%s+", " ")
    end
    return H.trim(s)
end

-- Remove the parts of a page that confuse the pattern-based parser and are
-- never needed for scraping: comments, scripts, styles, SVG, templates.
function H.prepare(body)
    body = tostring(body or "")
    body = body:gsub("<!%-%-.-%-%->", "")
    for _, tag in ipairs({ "script", "style", "svg", "template", "SCRIPT", "STYLE" }) do
        body = body:gsub("<" .. tag .. "[%s>].-</" .. tag .. "%s*>", "")
    end
    return body
end

-- Cut `body` between two plain markers (inclusive start). Missing markers keep
-- the whole remaining body, so a layout change degrades to slower parsing.
function H.slice(body, from, to)
    local s = 1
    if from then s = body:find(from, 1, true) or 1 end
    local e = #body
    if to then
        local found = body:find(to, s + 1, true)
        if found then e = found - 1 end
    end
    return body:sub(s, e)
end

-- Text between two plain markers, searching from `init`. Returns the inner
-- text and the end position, or nil.
function H.between(body, from, to, init)
    if not body then return nil end
    local s, e = body:find(from, init or 1, true)
    if not s then return nil end
    local s2 = body:find(to, e + 1, true)
    if not s2 then return nil end
    return body:sub(e + 1, s2 - 1), s2 + #to - 1
end

-- Every chunk between `from` and `to` markers (plain), in order.
function H.chunks(body, from, to)
    local out, pos = {}, 1
    while true do
        local inner, e = H.between(body, from, to, pos)
        if not inner then break end
        out[#out + 1] = inner
        pos = e + 1
    end
    return out
end

-- Parse HTML into a node tree. opts: from=, to= (see slice), limit=.
function H.parse(body, opts)
    opts = opts or {}
    body = tostring(body or "")
    if opts.from or opts.to then body = H.slice(body, opts.from, opts.to) end
    body = H.prepare(body)
    -- The parser's loop limit counts elements; bound it by size so malformed
    -- markup cannot spin forever, but never truncate a normal page.
    local limit = opts.limit or math.max(1000, math.floor(#body / 4))
    return parser().parse(body, limit)
end

function H.select(node, selector)
    if not node then return {} end
    return node:select(selector)
end

function H.first(node, selector)
    if not node then return nil end
    return node:select(selector)[1]
end

function H.text(node)
    if not node then return "" end
    return H.clean(node:getcontent())
end

-- Text with line breaks kept (descriptions).
function H.lines(node)
    if not node then return "" end
    return H.clean(node:getcontent(), true)
end

function H.attr(node, name)
    if not node or not node.attributes then return nil end
    local v = node.attributes[name]
    if v == nil or v == "" then return nil end
    return H.trim(H.decode(v))
end

function H.has_class(node, class)
    if not node or not node.classes then return false end
    for _, c in ipairs(node.classes) do if c == class then return true end end
    return false
end

-- First URL of a srcset ("a.jpg 1x, b.jpg 2x" -> "a.jpg").
function H.srcset_first(v)
    if not v then return nil end
    return v:match("^%s*([^,%s]+)")
end

-- Image URL of an <img>, honouring common lazy-loading attributes.
function H.img(node)
    if not node then return nil end
    for _, name in ipairs({ "data-src", "data-lazy-src", "data-original", "data-cfsrc", "data-url" }) do
        local v = H.attr(node, name)
        if v and not v:match("^data:") then return v end
    end
    local set = H.attr(node, "data-srcset") or H.attr(node, "srcset")
    local first = H.srcset_first(set)
    local src = H.attr(node, "src")
    if src and not src:match("^data:") then return src end
    return first
end

-- URL component encoding (RFC 3986 unreserved kept).
function H.encode(s)
    return (tostring(s or ""):gsub("[^%w%-._~]", function(c)
        return string.format("%%%02X", c:byte())
    end))
end

-- Query encoding with "+" for spaces (form style), used by many PHP sites.
function H.encode_form(s)
    return (H.encode(s):gsub("%%20", "+"))
end

-- Resolve `url` against `base` (scheme://host[/path]). Returns nil for
-- javascript:, data: and other unusable references. Only http(s) results.
function H.absolute(base, url)
    if not url then return nil end
    url = H.trim(H.decode(url))
    if url == "" or url:match("^javascript:") or url:match("^data:") or url:match("^#") then return nil end
    if url:match("^https?://") then return url end
    if url:match("^//") then return "https:" .. url end
    local origin = base:match("^(https?://[^/]+)")
    if not origin then return nil end
    if url:sub(1, 1) == "/" then return origin .. url end
    if url:match("^%a[%w+.-]*:") then return nil end
    local dir = base:match("^(https?://[^?#]*/)") or (origin .. "/")
    return dir .. url
end

-- Path part of an absolute or relative URL ("https://x/a/b?c" -> "/a/b?c").
function H.path(url)
    if not url then return nil end
    local p = url:match("^https?://[^/]+(/.*)$") or url
    if p:sub(1, 1) ~= "/" then p = "/" .. p end
    return p
end

-- Return a human-readable reason if the body is a browser challenge page or
-- a block page instead of real content, else nil.
function H.blocked(body)
    body = tostring(body or "")
    -- Cloudflare injects a passive bot-management beacon
    -- (/cdn-cgi/challenge-platform/scripts/jsd/...) into normal pages; ignore it.
    local head = body:sub(1, 20000):gsub("/cdn%-cgi/challenge%-platform/scripts/jsd/[^'\"]*", "")
    if head:find("<title>Just a moment", 1, true) or head:find("cf_chl_opt", 1, true)
        or head:find("cf-browser-verification", 1, true) or head:find("/cdn-cgi/challenge-platform/h/", 1, true) and head:find("cf-chl", 1, true) then
        return "Cloudflare browser challenge"
    end
    -- Short interstitials without the usual markup.
    if #body < 30000 and (head:find("Just a moment", 1, true) or head:find("challenge-platform", 1, true)
        or head:find("cf-challenge", 1, true)) then
        return "Cloudflare browser challenge"
    end
    if head:find("Attention Required! | Cloudflare", 1, true)
        or head:find("Sorry, you have been blocked", 1, true) then
        return "Cloudflare block page"
    end
    if head:find("DDoS-Guard", 1, true) and head:find("<title>DDoS", 1, true) then
        return "DDoS-Guard challenge"
    end
    return nil
end

function H.check(body, name)
    local reason = H.blocked(body)
    if reason then
        error((name or "Source") .. " is blocking this connection (" .. reason
            .. "). The e-reader cannot solve browser challenges; try another source.", 0)
    end
    return body
end

-- Pattern helper: iterate over every opening tag `<tag ...>` whose attribute
-- text contains `needle` (plain). Yields the attribute text and position.
function H.tags(body, tag, needle)
    local pos = 1
    local pat = "<" .. tag .. "([%s/][^>]*)>"
    return function()
        while true do
            local s, e, attrs = body:find(pat, pos)
            if not s then return nil end
            pos = e + 1
            if not needle or attrs:find(needle, 1, true) then return attrs, s, e end
        end
    end
end

-- Attribute value from an attribute string (as yielded by H.tags).
function H.attr_of(attrs, name)
    if not attrs then return nil end
    local esc = name:gsub("%-", "%%-")
    local v = attrs:match("[%s]" .. esc .. "%s*=%s*\"([^\"]*)\"")
        or attrs:match("[%s]" .. esc .. "%s*=%s*'([^']*)'")
        or attrs:match("[%s]" .. esc .. "%s*=%s*([^%s>\"']+)")
    if v then return H.trim(H.decode(v)) end
    return nil
end

return H
