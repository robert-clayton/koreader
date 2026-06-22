--[[
KavitaApi: thin OPDS client for a Kavita server.

Fetches OPDS feeds over HTTP(S) and normalizes Atom entries into a flat item
list the browser can render. Reuses KOReader's OPDS XML parser (opdsparser,
shipped with the stock opds plugin) lazily, so we don't depend on its load
order. Cover/thumbnail/PSE link rels mirror the stock OPDS browser.
--]]

local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local url = require("socket.url")
local logger = require("logger")

local KavitaApi = {
    catalog_type    = "application/atom%+xml",
    acquisition_rel = "^http://opds%-spec%.org/acquisition",
    stream_rel      = "http://vaemendis.net/opds-pse/stream",
    catalog_rel = {
        ["subsection"] = true,
        ["http://opds-spec.org/subsection"] = true,
        ["http://opds-spec.org/crawlable"] = true,
        ["http://opds-spec.org/sort/popular"] = true,
        ["http://opds-spec.org/sort/new"] = true,
    },
    image_rel = {
        ["http://opds-spec.org/image"] = true,
        ["http://opds-spec.org/cover"] = true,
    },
    thumbnail_rel = {
        ["http://opds-spec.org/image/thumbnail"] = true,
        ["http://opds-spec.org/thumbnail"] = true,
    },
}
KavitaApi.__index = KavitaApi

function KavitaApi.new(o)
    o = o or {}
    return setmetatable(o, KavitaApi)
end

-- Raw GET. Returns body string on 200, or nil, err.
function KavitaApi:fetch(item_url, headers_only)
    local sink = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local request = {
        url     = item_url,
        method  = headers_only and "HEAD" or "GET",
        headers = { ["Accept-Encoding"] = "identity" },
        sink    = ltn12.sink.table(sink),
    }
    local code, headers, status = socket.skip(1, http.request(request))
    socketutil:reset_timeout()
    if headers_only then return headers end
    if code == 200 then
        local body = table.concat(sink)
        if body ~= "" then return body end
        return nil, "empty response"
    end
    logger.warn("KavitaApi: fetch failed", item_url, code, status)
    return nil, status or code or "request failed"
end

function KavitaApi:getCatalog(item_url)
    local xml, err = self:fetch(item_url)
    if not xml then return nil, err end
    local OPDSParser = require("opdsparser") -- lazy: stock opds plugin dir is on path by runtime
    local ok, catalog = pcall(function() return OPDSParser:parse(xml) end)
    if not ok or not catalog then
        logger.warn("KavitaApi: parse error", catalog)
        return nil, "could not parse feed"
    end
    return catalog
end

-- Normalize a parsed catalog into { items = {...}, title, next_url }.
-- Each item: { title, author, text, summary, is_nav, nav_url,
--              image, thumbnail, acquisitions = {...}, pse = {...} }
function KavitaApi:itemsFromCatalog(catalog, item_url)
    local result = { items = {}, title = nil, next_url = nil }
    if not catalog then return result end
    local feed = catalog.feed or catalog
    local function abs(href) return href and url.absolute(item_url, href) or nil end

    if type(feed.title) == "string" then result.title = feed.title end

    if feed.link then
        for _, link in ipairs(feed.link) do
            if link.rel == "next" and link.href then
                result.next_url = abs(link.href)
            end
        end
    end

    for _, entry in ipairs(feed.entry or {}) do
        local item = { acquisitions = {} }
        if entry.link then
            for _, link in ipairs(entry.link) do
                local href = abs(link.href)
                if link.type and link.type:find(self.catalog_type)
                        and (not link.rel or self.catalog_rel[link.rel]) then
                    item.nav_url = href
                elseif link.rel then
                    if link.rel:match(self.acquisition_rel) then
                        table.insert(item.acquisitions,
                            { type = link.type, href = href, title = link.title })
                    elseif link.rel == self.stream_rel then
                        local count, last_read
                        for k, v in pairs(link) do
                            if type(k) == "string" then
                                if k:sub(-6) == ":count" then count = tonumber(v)
                                elseif k:sub(-9) == ":lastRead" then last_read = tonumber(v) end
                            end
                        end
                        item.pse = { href = href, count = count,
                                     last_read = last_read and last_read > 0 and last_read or nil }
                    elseif self.thumbnail_rel[link.rel] then
                        item.thumbnail = href
                    elseif self.image_rel[link.rel] then
                        item.image = href
                    end
                end
            end
        end

        local title = "Unknown"
        if type(entry.title) == "string" then
            title = entry.title
        elseif type(entry.title) == "table" and entry.title.div then
            title = entry.title.div
        end
        item.title = title

        local author
        if type(entry.author) == "table" and entry.author.name then
            author = entry.author.name
            if type(author) == "table" then
                author = #author > 0 and table.concat(author, ", ") or nil
            end
        end
        item.author = author
        item.text = author and (title .. " — " .. author) or title
        item.summary = entry.content or entry.summary

        -- A navigation entry (library/series/folder) has a subsection link and
        -- no way to actually acquire/stream content directly.
        item.is_nav = item.nav_url ~= nil and #item.acquisitions == 0 and item.pse == nil
        table.insert(result.items, item)
    end
    return result
end

function KavitaApi:getItems(item_url)
    local catalog, err = self:getCatalog(item_url)
    if not catalog then return nil, err end
    return self:itemsFromCatalog(catalog, item_url)
end

return KavitaApi
