--[[
KavitaReader: opens a Kavita publication.

On a leaf item it presents the "ask each time" chooser:
  * Page stream (OPDS-PSE) for paged content (comics/manga) — reuses KOReader's
    OPDSPSE, which is already Kavita-progress-aware.
  * Download & read for acquisition links (epub/cbz/pdf), saved locally then
    opened in the reader.
--]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocumentRegistry = require("document/documentregistry")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local http = require("socket.http")
local lfs = require("libs/libkoreader-lfs")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local url = require("socket.url")
local util = require("util")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local KavitaReader = {}

local function download_dir()
    local dir = G_reader_settings:readSetting("download_dir")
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

function KavitaReader:_openFile(browser, file)
    UIManager:close(browser)
    if browser.close_callback then browser.close_callback() end
    require("apps/reader/readerui"):showReader(file)
end

function KavitaReader:stream(it, from_page)
    local OPDSPSE = require("opdspse") -- stock opds plugin; on path by runtime
    -- apiKey lives in the URL, so no username/password needed.
    OPDSPSE:streamPages(it.pse.href, it.pse.count, false, nil, nil, from_page)
end

function KavitaReader:download(browser, it, acq)
    local ft = filetype_for(acq)
    local dir = download_dir()
    local name = util.getSafeFilename((it.title or "book") .. "." .. ft, dir)
    local path = dir .. "/" .. name

    local function do_download()
        UIManager:show(InfoMessage:new{ text = _("Downloading…"), timeout = 1 })
        UIManager:scheduleIn(0.1, function()
            local fh = io.open(path, "w")
            if not fh then
                UIManager:show(InfoMessage:new{ text = _("Cannot write download file.") })
                return
            end
            socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
            local code = socket.skip(1, http.request{
                url     = acq.href,
                headers = { ["Accept-Encoding"] = "identity" },
                sink    = ltn12.sink.file(fh),
            })
            socketutil:reset_timeout()
            if code == 200 then
                logger.dbg("KavitaReader: downloaded", path)
                self:_openFile(browser, path)
            else
                os.remove(path)
                UIManager:show(InfoMessage:new{ text = T(_("Download failed (%1)."), tostring(code)) })
            end
        end)
    end

    if lfs.attributes(path) then
        UIManager:show(ConfirmBox:new{
            text = T(_("%1 already exists."), name),
            ok_text = _("Re-download"),
            ok_callback = do_download,
            cancel_text = _("Read existing"),
            cancel_callback = function() self:_openFile(browser, path) end,
        })
    else
        do_download()
    end
end

-- The "ask each time" chooser for a leaf item.
function KavitaReader:showOpenDialog(browser, it)
    local buttons = {}

    if it.pse and it.pse.count then
        local row = { {
            text = "\u{23EE} " .. _("Stream pages"),
            callback = function()
                UIManager:close(browser._open_dialog)
                self:stream(it)
            end,
        } }
        if it.pse.last_read then
            table.insert(row, {
                text = "\u{25B6} " .. T(_("Resume p.%1"), it.pse.last_read),
                callback = function()
                    UIManager:close(browser._open_dialog)
                    self:stream(it, it.pse.last_read)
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
                    self:download(browser, it, acq)
                end,
            } })
        end
    end

    if #buttons == 0 then
        UIManager:show(InfoMessage:new{ text = _("Nothing to open for this item.") })
        return
    end

    browser._open_dialog = ButtonDialog:new{
        title = it.title or _("Open"),
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(browser._open_dialog)
end

return KavitaReader
