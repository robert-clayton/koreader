--[[
CoverCache: download Kavita cover images to a local disk cache.

Writes are atomic (temp + rename) and only recognized image bytes are kept, so
a killed download subprocess can't leave a truncated/garbage cover cached
forever. The folder is bounded by an LRU-by-mtime prune and can be cleared.
ImageWidget sniffs format by magic bytes, but gates on the file *extension*, so
files are named by detected format.
--]]

local DataStorage = require("datastorage")
local KavitaUtil = require("kavitautil")
local http = require("socket.http")
local ltn12 = require("ltn12")
local lfs = require("libs/libkoreader-lfs")
local socket = require("socket")
local socketutil = require("socketutil")
local logger = require("logger")

local CoverCache = {
    dir = DataStorage:getDataDir() .. "/cache/kavita",
    exts = { "jpg", "png", "gif", "webp" },
    max_files = 800, -- soft cap; oldest evicted beyond this
}

local function ensure_dir(d)
    if lfs.attributes(d, "mode") ~= "directory" then
        local ok, err = lfs.mkdir(d)
        if not ok and lfs.attributes(d, "mode") ~= "directory" then
            logger.warn("CoverCache: cannot create dir", d, err)
            return false
        end
    end
    return true
end

-- Stable filename key from a URL (two independent rolling hashes).
local function key_for(s)
    local h1, h2 = 5381, 0
    for i = 1, #s do
        local b = s:byte(i)
        h1 = (h1 * 33 + b) % 4294967296
        h2 = (h2 * 65599 + b) % 4294967296
    end
    return string.format("%08x%08x", h1, h2)
end

-- Recognized image format -> extension, or nil to reject non-image content
-- (HTML error pages, login redirects, garbage) so it isn't cached as a cover.
local function image_ext(data)
    if type(data) ~= "string" or #data < 12 then return nil end
    local b1, b2, b3, b4 = data:byte(1, 4)
    if b1 == 0xFF and b2 == 0xD8 then return "jpg" end
    if b1 == 0x89 and b2 == 0x50 and b3 == 0x4E and b4 == 0x47 then return "png" end
    if b1 == 0x47 and b2 == 0x49 and b3 == 0x46 then return "gif" end
    if b1 == 0x52 and b2 == 0x49 and b3 == 0x46 and b4 == 0x46 and data:sub(9, 12) == "WEBP" then return "webp" end
    return nil
end

local function download(item_url)
    local sink = {}
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local code = socket.skip(1, http.request{
        url     = item_url,
        method  = "GET",
        headers = { ["Accept-Encoding"] = "identity" },
        sink    = ltn12.sink.table(sink),
    })
    socketutil:reset_timeout()
    if code == 200 then
        local data = table.concat(sink)
        if #data > 0 then return data end
    end
    logger.warn("CoverCache: download failed", KavitaUtil.redact(item_url), tostring(code))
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
function CoverCache:getFile(item_url)
    if not item_url or item_url == "" then return nil end
    if not ensure_dir(self.dir) then return nil end
    local key = key_for(item_url)
    local existing = self:_existing(key)
    if existing then return existing end

    local data = download(item_url)
    if not data then return nil end
    local ext = image_ext(data)
    if not ext then
        logger.warn("CoverCache: not a recognized image, rejecting", KavitaUtil.redact(item_url))
        return nil
    end

    -- Atomic: write a temp file, fsync via close, rename into place.
    local final = self.dir .. "/" .. key .. "." .. ext
    local tmp = final .. ".part"
    local f = io.open(tmp, "wb")
    if not f then
        logger.warn("CoverCache: cannot open temp file", tmp)
        return nil
    end
    local ok_w = f:write(data)
    local ok_c = f:close()
    if not ok_w or not ok_c then
        os.remove(tmp)
        return nil
    end
    os.rename(tmp, final)
    self:_pruneSoon()
    return final
end

-- Is the cover already on disk (no network)?
function CoverCache:cachedFile(item_url)
    if not item_url or item_url == "" then return nil end
    return self:_existing(key_for(item_url))
end

-- Evict oldest files beyond max_files; also clean stray .part temp files.
function CoverCache:prune()
    if lfs.attributes(self.dir, "mode") ~= "directory" then return end
    local files = {}
    for entry in lfs.dir(self.dir) do
        if entry ~= "." and entry ~= ".." then
            local p = self.dir .. "/" .. entry
            local a = lfs.attributes(p)
            if a and a.mode == "file" then
                if entry:match("%.part$") then
                    os.remove(p)
                else
                    table.insert(files, { path = p, mtime = a.modification or 0 })
                end
            end
        end
    end
    if #files <= self.max_files then return end
    table.sort(files, function(x, y) return x.mtime < y.mtime end)
    for i = 1, #files - self.max_files do
        os.remove(files[i].path)
    end
end

function CoverCache:_pruneSoon()
    self._writes_since_prune = (self._writes_since_prune or 0) + 1
    if self._writes_since_prune >= 50 then
        self._writes_since_prune = 0
        self:prune()
    end
end

-- Delete everything in the cache; returns the number of files removed.
function CoverCache:clear()
    if lfs.attributes(self.dir, "mode") ~= "directory" then return 0 end
    local n = 0
    for entry in lfs.dir(self.dir) do
        if entry ~= "." and entry ~= ".." then
            if os.remove(self.dir .. "/" .. entry) then n = n + 1 end
        end
    end
    return n
end

-- Exposed for unit tests.
CoverCache._key_for = key_for
CoverCache._image_ext = image_ext

return CoverCache
