--[[
KavitaReader: opens a Kavita publication.

On a leaf item it presents the "ask each time" chooser:
  * Page stream (OPDS-PSE) for paged content (comics/manga) — reuses KOReader's
    OPDSPSE, which is already Kavita-progress-aware.
  * Download & read for acquisition links (epub/cbz/pdf), saved locally then
    opened in the reader (the browser stays open underneath, so closing the
    book returns to Kavita).
--]]

local BD = require("ui/bidi")
local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocumentRegistry = require("document/documentregistry")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local KavitaReader = {}

local function download_dir()
    -- Prefer a user-visible folder (download_dir/lastdir) over the hidden
    -- .adds install tree.
    local dir = G_reader_settings:readSetting("download_dir") or G_reader_settings:readSetting("lastdir")
    if dir and lfs.attributes(dir, "mode") == "directory" then return dir end
    dir = DataStorage:getDataDir() .. "/kavita-downloads"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    return dir
end

-- Best file extension for an acquisition link (suffix, else MIME mapping).
local function filetype_for(acq)
    local ft = util.getFileNameSuffix(acq.href or "")
    if ft and ft ~= "" and DocumentRegistry:hasProvider("dummy." .. ft) then
        return ft
    end
    if acq.type and DocumentRegistry:hasProvider(nil, acq.type) then
        return DocumentRegistry:mimeToExt(acq.type)
    end
    return (ft and ft ~= "") and ft or "epub"
end

-- Short stable discriminator from the acquisition href so two items sharing a
-- title don't collide on the same local filename.
local function href_tag(href)
    if type(href) ~= "string" or href == "" then return "" end
    local h = 5381
    for i = 1, #href do h = (h * 33 + href:byte(i)) % 4294967296 end
    return string.format("-%08x", h)
end

KavitaReader.filetype_for = filetype_for -- exposed for tests

function KavitaReader:_openFile(file)
    -- Keep the Kavita browser open underneath; the reader stacks above it.
    require("apps/reader/readerui"):showReader(file)
end

function KavitaReader:stream(it, from_page)
    local ok, OPDSPSE = pcall(require, "opdspse")
    if not ok or not OPDSPSE then
        UIManager:show(InfoMessage:new{ text = _("Enable the built-in OPDS plugin to stream pages.") })
        return
    end
    NetworkMgr:runWhenConnected(function()
        OPDSPSE:streamPages(it.pse.href, it.pse.count, false, nil, nil, from_page)
    end)
end

function KavitaReader:download(it, acq)
    local ft = filetype_for(acq)
    local dir = download_dir()
    local base = (it.title and it.title ~= "" and it.title ~= _("Unknown")) and it.title or "book"
    local name = util.getSafeFilename(base .. href_tag(acq.href) .. "." .. ft, dir)
    local path = dir .. "/" .. name

    local function do_download()
        NetworkMgr:runWhenConnected(function()
            UIManager:show(InfoMessage:new{ text = _("Downloading…"), timeout = 1 })
            UIManager:scheduleIn(0.1, function()
                local tmp = path .. ".part"
                local fh = io.open(tmp, "wb")
                if not fh then
                    UIManager:show(InfoMessage:new{ text = _("Cannot write the download file.") })
                    return
                end
                socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
                local code = socket.skip(1, http.request{
                    url     = acq.href,
                    headers = { ["Accept-Encoding"] = "identity" },
                    sink    = socketutil.file_sink and socketutil.file_sink(fh) or ltn12.sink.file(fh),
                })
                socketutil:reset_timeout()
                if code == 200 then
                    os.rename(tmp, path) -- atomic; never clobber the old file on failure
                    self:_openFile(path)
                else
                    pcall(function() fh:close() end)
                    os.remove(tmp)
                    UIManager:show(InfoMessage:new{ text = T(_("Download failed (%1)."), tostring(code)) })
                end
            end)
        end)
    end

    if lfs.attributes(path) then
        UIManager:show(ConfirmBox:new{
            text = T(_("%1 already exists."), BD.filename(name)),
            ok_text = _("Re-download"),
            ok_callback = do_download,
            cancel_text = _("Read existing"),
            cancel_callback = function() self:_openFile(path) end,
        })
    else
        do_download()
    end
end

-- The "ask each time" chooser for a leaf item.
function KavitaReader:showOpenDialog(browser, it)
    local buttons = {}

    if it.pse and it.pse.href and it.pse.count and it.pse.count > 0 then
        local row = { {
            text = "\u{23EE} " .. _("Stream pages"),
            callback = function()
                UIManager:close(browser._open_dialog)
                self:stream(it)
            end,
        } }
        if it.pse.last_read then
            -- Kavita's lastRead is 0-based; show and resume at the 1-based page.
            local human = it.pse.last_read + 1
            table.insert(row, {
                text = "\u{25B6} " .. T(_("Resume p.%1"), human),
                callback = function()
                    UIManager:close(browser._open_dialog)
                    self:stream(it, human)
                end,
            })
        end
        table.insert(buttons, row)
    end

    for _idx, acq in ipairs(it.acquisitions or {}) do
        if acq.href and acq.type ~= "borrow" then
            local ft = filetype_for(acq)
            table.insert(buttons, { {
                text = "\u{2B07} " .. T(_("Download & read (%1)"), string.upper(ft)),
                callback = function()
                    UIManager:close(browser._open_dialog)
                    self:download(it, acq)
                end,
            } })
        end
    end

    if #buttons == 0 then
        UIManager:show(InfoMessage:new{ text = _("Nothing to open for this item.") })
        return
    end

    local title = it.title
    if not title or title == "" or title == _("Unknown") then title = _("Open") end
    browser._open_dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(browser._open_dialog)
end

return KavitaReader
