--[[
CoverCache: download Kavita cover images to a local disk cache.

ImageWidget gates on DocumentRegistry:isImageFile(), which checks the file
*extension* (the decoder itself is magic-based). Kavita also mislabels content
types (a PNG served as image/jpeg), so we sniff the real format from magic
bytes and save with the correct extension. Returns a local path the mosaic
hands to ImageWidget (which then does its own decode + blitbuffer caching).
--]]

local DataStorage = require("datastorage")
local http = require("socket.http")
local ltn12 = require("ltn12")
local lfs = require("libs/libkoreader-lfs")
local socket = require("socket")
local socketutil = require("socketutil")
local logger = require("logger")

local CoverCache = {
    dir = DataStorage:getDataDir() .. "/cache/kavita",
    exts = { "jpg", "png", "gif", "webp" },
}

local function ensure_dir(d)
    if lfs.attributes(d, "mode") ~= "directory" then
        lfs.mkdir(d)
    end
end

-- Stable filename key from a URL (two independent rolling hashes).
local function key_for(url)
    local h1, h2 = 5381, 0
    for i = 1, #url do
        local b = url:byte(i)
        h1 = (h1 * 33 + b) % 4294967296
        h2 = (h2 * 65599 + b) % 4294967296
    end
    return string.format("%08x%08x", h1, h2)
end

-- Detect image format from magic bytes -> file extension.
local function ext_for(data)
    local b1, b2, b3, b4 = data:byte(1, 4)
    if b1 == 0xFF and b2 == 0xD8 then return "jpg" end
    if b1 == 0x89 and b2 == 0x50 and b3 == 0x4E and b4 == 0x47 then return "png" end
    if b1 == 0x47 and b2 == 0x49 and b3 == 0x46 then return "gif" end
    if b1 == 0x52 and b2 == 0x49 and b3 == 0x46 and b4 == 0x46 then return "webp" end
    return "jpg" -- default; renderImageFile sniffs actual content anyway
end

local function download(url)
    local sink = {}
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local code = socket.skip(1, http.request{
        url     = url,
        method  = "GET",
        headers = { ["Accept-Encoding"] = "identity" },
        sink    = ltn12.sink.table(sink),
    })
    socketutil:reset_timeout()
    if code == 200 then
        local data = table.concat(sink)
        if #data > 0 then return data end
    end
    logger.warn("CoverCache: download failed", url, code)
    return nil
end

function CoverCache:_existing(key)
    for _, e in ipairs(self.exts) do
        local p = self.dir .. "/" .. key .. "." .. e
        local a = lfs.attributes(p)
        if a and a.size and a.size > 0 then return p end
    end
    return nil
end

-- Return a local path to the cover for `url`, downloading + caching if needed.
-- Returns nil on failure (caller falls back to a text tile).
function CoverCache:getFile(url)
    if not url or url == "" then return nil end
    ensure_dir(self.dir)
    local key = key_for(url)
    local existing = self:_existing(key)
    if existing then return existing end
    local data = download(url)
    if not data then return nil end
    local path = self.dir .. "/" .. key .. "." .. ext_for(data)
    local f = io.open(path, "wb")
    if not f then
        logger.warn("CoverCache: cannot write", path)
        return nil
    end
    f:write(data)
    f:close()
    return path
end

-- Is the cover already on disk (no network)?
function CoverCache:cachedFile(url)
    if not url or url == "" then return nil end
    return self:_existing(key_for(url))
end

return CoverCache
