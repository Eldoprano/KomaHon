-- Toonily (English webtoons). Madara theme; adapted from Keiyoushi (Apache-2.0).
-- Mature titles are hidden by the site unless its "toonily-mature" cookie is set;
-- this adapter keeps the site default.
local HERE = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local Madara = dofile(HERE .. "../sources/lib/madara.lua")
local H = dofile(HERE .. "../sources/lib/html.lua")
local BASE = "https://toonily.com"
return Madara.new({
    id = "toonily", name = "Toonily", lang = "en", version = 1, nsfw = true,
    mihon = { name = "Toonily", dir_aliases = { webtoon = true } },
    base_url = BASE, manga_path = "serie",
    icon_url = "https://static.tnlycdn.com/2017/10/toonily_favicon2-300x300.png",
    description = "Large English webtoon (manhwa) site. Mixed content; mature titles hidden by default.",
    -- The site redirects ?s= to /search/<slug>/ and drops the page number.
    search = function(self, http, query, page, sort, cards)
        local slug = query:lower():gsub("[^%w]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
        page = math.max(1, math.floor(tonumber(page) or 1))
        local url = BASE .. "/search/" .. (slug ~= "" and (H.encode(slug) .. "/") or "")
            .. (page > 1 and ("page/" .. page .. "/") or "") .. (sort and ("?m_orderby=" .. sort) or "")
        return cards(H.check(http:get(url, { ["Referer"] = BASE .. "/" }), self.name))
    end,
})
