--[[
KavitaBrowser: a Menu subclass that walks Kavita's OPDS feeds and renders them
as a cover-art mosaic (navigation entries fall back to text tiles).
--]]

local CoverCache = require("covercache")
local FFIUtil = require("ffi/util")
local InfoMessage = require("ui/widget/infomessage")
local KavitaMosaic = require("kavitamosaic")
local KavitaReader = require("kavitareader")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")

local KavitaBrowser = Menu:extend{
    name = "kavita_browser",
    is_borderless = true,
    is_popout = false,
    is_enable_shortcut = false, -- no Q/W/E keyboard letters on tiles
    title = "Kavita",
    -- mosaic grid geometry
    nb_cols_portrait = 3,
    nb_rows_portrait = 3,
    nb_cols_landscape = 4,
    nb_rows_landscape = 2,
    _do_center_partial_rows = false,
    -- injected by caller: api, close_callback
}

-- Install mosaic rendering (overrides Menu's list rendering).
KavitaBrowser._recalculateDimen = KavitaMosaic._recalculateDimen
KavitaBrowser._updateItemsBuildUI = KavitaMosaic._updateItemsBuildUI
KavitaBrowser.updateItems = KavitaMosaic.updateItems
KavitaBrowser._startCoverLoading = KavitaMosaic._startCoverLoading

function KavitaBrowser:init()
    self.item_table = self.item_table or {}
    self.nav_stack = {} -- breadcrumbs: { {url=, title=}, ... }
    self.cover_cache = CoverCache
    self.title_bar_left_icon = "appbar.menu"
    Menu.init(self)
end

-- Fetch a feed and show it. is_back = true when navigating up (don't push).
function KavitaBrowser:openUrl(item_url, title, is_back)
    local res, err = self.api:getItems(item_url)
    if not res then
        UIManager:show(InfoMessage:new{
            text = _("Could not load Kavita feed:\n") .. tostring(err),
        })
        return
    end
    if not is_back then
        table.insert(self.nav_stack, { url = item_url, title = title })
    end
    local item_table = {}
    for _, it in ipairs(res.items) do
        table.insert(item_table, { text = it.text, kavita = it })
    end
    self:switchItemTable(title or res.title or "Kavita", item_table)
    self:_prefetchCovers() -- one background fetch for the whole feed's covers
    logger.dbg("KavitaBrowser: opened", item_url, "items:", #res.items)

    -- Dev hook: auto-open the first leaf's chooser (for headless screenshots).
    if not self._auto_opened and os.getenv("KAVITA_AUTO_OPEN") == "1" then
        for _, entry in ipairs(self.item_table) do
            if entry.kavita and not entry.kavita.is_nav then
                self._auto_opened = true
                local it = entry.kavita
                UIManager:scheduleIn(0.6, function()
                    if os.getenv("KAVITA_AUTO_READ") == "1" and it.acquisitions and it.acquisitions[1] then
                        KavitaReader:download(self, it, it.acquisitions[1])
                    else
                        self:onMenuSelect(entry)
                    end
                end)
                break
            end
        end
    end
end

-- Fork ONE subprocess to download every uncached cover in the current feed, so
-- flipping mosaic pages finds them already on disk. The mosaic's poller picks
-- them up as they land.
function KavitaBrowser:_prefetchCovers()
    if self._cover_pid then
        FFIUtil.terminateSubProcess(self._cover_pid)
        self._cover_pid = nil
    end
    local urls = {}
    for _, entry in ipairs(self.item_table) do
        local it = entry.kavita
        local u = it and (it.thumbnail or it.image)
        if u and not self.cover_cache:cachedFile(u) then
            table.insert(urls, u)
        end
    end
    if #urls == 0 then return end
    local cover_cache = self.cover_cache
    self._cover_pid = FFIUtil.runInSubProcess(function()
        for _, u in ipairs(urls) do
            cover_cache:getFile(u)
        end
    end)
end

function KavitaBrowser:onMenuSelect(item)
    local it = item.kavita
    if not it then return true end
    if it.is_nav and it.nav_url then
        self:openUrl(it.nav_url, it.title)
    else
        -- Publication leaf: "ask each time" stream/download chooser.
        KavitaReader:showOpenDialog(self, it)
    end
    return true
end

function KavitaBrowser:onMenuHold(item)
    return self:onMenuSelect(item)
end

function KavitaBrowser:onCloseWidget()
    -- stop the background cover poller and reap the downloader subprocess
    if self._cover_update_action then
        UIManager:unschedule(self._cover_update_action)
        self._cover_update_action = nil
    end
    if self._cover_pid then
        FFIUtil.terminateSubProcess(self._cover_pid)
        self._cover_pid = nil
    end
    if Menu.onCloseWidget then
        Menu.onCloseWidget(self)
    end
end

function KavitaBrowser:onReturn()
    if #self.nav_stack <= 1 then
        UIManager:close(self)
        if self.close_callback then self.close_callback() end
        return true
    end
    table.remove(self.nav_stack) -- drop current
    local prev = self.nav_stack[#self.nav_stack]
    self:openUrl(prev.url, prev.title, true)
    return true
end

return KavitaBrowser
