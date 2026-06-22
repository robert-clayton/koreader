--[[
KavitaBrowser: a Menu subclass that walks Kavita's OPDS feeds and renders them
as a cover-art mosaic (navigation entries fall back to text tiles).

Up-navigation uses stock Menu's `paths` breadcrumb so the on-screen return
arrow works on touch-only devices. Feeds are network-gated, paginate lazily via
rel="next", and prefetch covers for the current + next page in a forked
subprocess that is reaped (and standby-balanced) independently of the UI.
--]]

local CoverCache = require("covercache")
local FFIUtil = require("ffi/util")
local InfoMessage = require("ui/widget/infomessage")
local KavitaMosaic = require("kavitamosaic")
local KavitaReader = require("kavitareader")
local KavitaUtil = require("kavitautil")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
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
    self.paths = {} -- breadcrumb of parent feeds; drives the return arrow
    self.cover_cache = CoverCache
    self._pids = {} -- forked cover-downloader pids awaiting reap
    Menu.init(self)
end

-- Fetch + render a feed. Network-gated; mutates the breadcrumb only on success
-- (via on_ok, before render so the return arrow reflects the new depth).
function KavitaBrowser:_loadFeed(item_url, title, on_ok)
    NetworkMgr:runWhenConnected(function()
        local res, err = self.api:getItems(item_url)
        if not res then
            UIManager:show(InfoMessage:new{ text = _("Could not load Kavita feed:\n") .. tostring(err) })
            return
        end
        if on_ok then on_ok() end
        self.cur_url, self.cur_title = item_url, title
        self.next_url = res.next_url
        self._next_pending = false

        local item_table = {}
        for _i, it in ipairs(res.items) do
            table.insert(item_table, { text = it.text, kavita = it })
        end
        self:switchItemTable(title or res.title or "Kavita", item_table)
        self:_prefetchCovers()
        logger.dbg("KavitaBrowser: opened", KavitaUtil.redact(item_url), "items:", #res.items)
    end)
end

-- Entry point: load the root feed.
function KavitaBrowser:openUrl(item_url, title)
    self.paths = {}
    self:_loadFeed(item_url, title)
end

function KavitaBrowser:onMenuSelect(item)
    local it = item.kavita
    if not it then return true end
    if it.is_nav and it.nav_url then
        local parent = { url = self.cur_url, title = self.cur_title }
        self:_loadFeed(it.nav_url, it.title, function()
            table.insert(self.paths, parent) -- push only on successful load
        end)
    else
        KavitaReader:showOpenDialog(self, it)
    end
    return true
end

function KavitaBrowser:onMenuHold(item)
    return self:onMenuSelect(item)
end

function KavitaBrowser:onReturn()
    if #self.paths == 0 then
        UIManager:close(self)
        if self.close_callback then self.close_callback() end
        return true
    end
    local parent = self.paths[#self.paths]
    self:_loadFeed(parent.url, parent.title, function()
        table.remove(self.paths) -- pop only on successful load
    end)
    return true
end

-- Lazy pagination: on reaching the last loaded page, fetch + append rel="next".
function KavitaBrowser:onNextPage()
    local ret = Menu.onNextPage(self)
    if self.page == self.page_num and self.next_url and not self._next_pending then
        self._next_pending = true
        local more_url = self.next_url
        NetworkMgr:runWhenConnected(function()
            local res = self.api:getItems(more_url)
            self._next_pending = false
            if res and #res.items > 0 then
                for _i, it in ipairs(res.items) do
                    table.insert(self.item_table, { text = it.text, kavita = it })
                end
                self.next_url = res.next_url
                self:updateItems() -- recompute page_num, keep current page
                self:_prefetchCovers()
            end
        end)
    end
    return ret
end

-- Prefetch covers for the current + next page (not the whole feed) in a forked
-- subprocess; the mosaic poller swaps them in as they land on disk.
function KavitaBrowser:_prefetchCovers()
    if self._cover_pid then
        FFIUtil.terminateSubProcess(self._cover_pid) -- reaper collects it
        self._cover_pid = nil
    end
    local perpage = self.perpage or 9
    local first = ((self.page or 1) - 1) * perpage + 1
    local last = first + 2 * perpage - 1
    local urls, seen = {}, {}
    for i = first, last do
        local entry = self.item_table[i]
        local it = entry and entry.kavita
        local u = it and (it.thumbnail or it.image)
        if u and not seen[u] and not self.cover_cache:cachedFile(u) then
            seen[u] = true
            table.insert(urls, u)
        end
    end
    if #urls == 0 then return end
    local cover_cache = self.cover_cache
    local pid = FFIUtil.runInSubProcess(function()
        for _i, u in ipairs(urls) do cover_cache:getFile(u) end
    end)
    if pid then
        UIManager:preventStandby()
        table.insert(self._pids, pid)
        self._cover_pid = pid
        self:_scheduleReaper()
    end
end

-- Reap finished downloader subprocesses (independent of the cover poller) and
-- balance the preventStandby issued at fork time.
function KavitaBrowser:_scheduleReaper()
    if self._reaper_scheduled then return end
    self._reaper_scheduled = true
    local action
    action = function()
        local still = {}
        for _i, pid in ipairs(self._pids) do
            if FFIUtil.isSubProcessDone(pid) then
                UIManager:allowStandby()
                if self._cover_pid == pid then self._cover_pid = nil end
            else
                table.insert(still, pid)
            end
        end
        self._pids = still
        if #self._pids > 0 then
            UIManager:scheduleIn(1, action)
        else
            self._reaper_scheduled = false
        end
    end
    UIManager:scheduleIn(1, action)
end

function KavitaBrowser:onCloseWidget()
    if self._cover_update_action then
        UIManager:unschedule(self._cover_update_action)
        self._cover_update_action = nil
    end
    if self._open_dialog then
        UIManager:close(self._open_dialog)
        self._open_dialog = nil
    end
    -- terminate + best-effort reap all tracked subprocesses, balancing standby
    for _i, pid in ipairs(self._pids or {}) do
        FFIUtil.terminateSubProcess(pid)
        FFIUtil.isSubProcessDone(pid)
        UIManager:allowStandby()
    end
    self._pids = {}
    self._cover_pid = nil
    if self.item_group then self.item_group:free() end -- free this page's cover bbs
    if Menu.onCloseWidget then Menu.onCloseWidget(self) end
end

return KavitaBrowser
