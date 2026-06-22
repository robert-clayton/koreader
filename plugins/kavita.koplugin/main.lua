--[[
Kavita plugin: entry point.

Presents the Kavita cover browser as the home screen (Kavita-first, while the
stock file manager stays reachable), registers a file-manager menu, and holds
server settings.

Requires the built-in "OPDS" plugin to be enabled (it provides the OPDS feed
parser and page-streamer this plugin reuses).
--]]

local BD = require("ui/bidi")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local KavitaApi = require("kavitaapi")
local KavitaBrowser = require("kavitabrowser")
local _ = require("gettext")
local T = require("ffi/util").template

-- Open the Kavita home only once per app launch, not on every file-manager
-- (re)instantiation (e.g. after closing a book).
local did_autostart = false

local Kavita = WidgetContainer:extend{
    name = "kavita",
    settings_file = DataStorage:getSettingsDir() .. "/kavita.lua",
}

function Kavita:init()
    self.settings = LuaSettings:open(self.settings_file)
    -- No default: the server URL (which carries the API key) is user-supplied.
    self.server_url = self.settings:readSetting("server_url")

    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end

    -- Kavita-first home: open the browser once at startup, in the file-manager
    -- context, when enabled (default on) and a server URL is configured.
    local enabled = self.settings:nilOrTrue("autostart")
    local in_fm = not (self.ui and self.ui.document)
    if enabled and in_fm and self.server_url and not did_autostart then
        did_autostart = true
        UIManager:nextTick(function() self:showBrowser() end)
    end
end

function Kavita:addToMainMenu(menu_items)
    if self.ui.document then return end -- file-manager menu only
    menu_items.kavita = {
        text = _("Kavita"),
        sorting_hint = "search", -- deterministic placement; no userpatch needed
        sub_item_table = {
            {
                text = _("Open Kavita library"),
                callback = function() self:showBrowser() end,
            },
            {
                text = _("Open Kavita at startup"),
                checked_func = function() return self.settings:nilOrTrue("autostart") end,
                callback = function()
                    self.settings:flipNilOrTrue("autostart")
                    self.settings:flush()
                end,
            },
            {
                text = _("Set server URL…"),
                keep_menu_open = true,
                callback = function() self:editServerUrl() end,
            },
            {
                text = _("Set up progress sync…"),
                keep_menu_open = true,
                callback = function() self:setupProgressSync() end,
            },
            {
                text = _("Clear cover cache"),
                keep_menu_open = true,
                callback = function()
                    local n = require("covercache"):clear()
                    UIManager:show(InfoMessage:new{ text = T(_("Cleared %1 cached cover file(s)."), n) })
                end,
            },
        },
    }
end

function Kavita:showBrowser()
    if not self.server_url or self.server_url == "" then
        -- First run: ask for the server URL rather than opening an empty browser.
        self:editServerUrl()
        return
    end
    if self.browser then return end
    local api = KavitaApi.new{ base_url = self.server_url }
    self.browser = KavitaBrowser:new{
        api = api,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title = _("Kavita"),
        close_callback = function() self.browser = nil end,
    }
    UIManager:show(self.browser)
    self.browser:openUrl(self.server_url, _("Kavita"))
end

function Kavita:editServerUrl()
    local dialog
    dialog = InputDialog:new{
        title = _("Kavita OPDS URL"),
        input = self.server_url or "",
        input_hint = "https://host/api/opds/<apikey>",
        description = _("Paste the OPDS URL from Kavita (User settings → 3rd party clients). HTTPS is recommended — the API key travels inside the URL."),
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    local v = dialog:getInputText()
                    UIManager:close(dialog)
                    if v and v ~= "" then
                        self.server_url = v
                        self.settings:saveSetting("server_url", v)
                        self.settings:flush()
                        -- live refresh: (re)open the library on the new server
                        if self.browser then
                            UIManager:close(self.browser)
                            self.browser = nil
                        end
                        self:showBrowser()
                    end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Pre-fill KOReader's Progress Sync (kosync) with Kavita's sync endpoint: the
-- OPDS URL with /api/opds/ swapped for /api/koreader/ (same API key). Syncs
-- *downloaded* EPUB/PDF/CBZ; streamed comics resume from Kavita's own page
-- progress separately.
function Kavita:setupProgressSync()
    if not self.server_url or self.server_url == "" then
        UIManager:show(InfoMessage:new{ text = _("Set your Kavita server URL first.") })
        return
    end
    local kosync_url = self.server_url:gsub("/api/opds/", "/api/koreader/")
    if kosync_url == self.server_url then
        UIManager:show(InfoMessage:new{
            text = _("Could not derive the Kavita sync URL.\nExpected a .../api/opds/<key> address."),
        })
        return
    end
    -- Seed a full kosync settings table (so sync_forward etc. are not left nil,
    -- which would silently disable forward sync) only if kosync isn't set up yet.
    local kosync = G_reader_settings:readSetting("kosync")
    if type(kosync) ~= "table" then
        kosync = {
            auto_sync = false,
            sync_forward = 1,  -- SYNC_STRATEGY.PROMPT
            sync_backward = 3, -- SYNC_STRATEGY.DISABLE
            checksum_method = 0, -- CHECKSUM_METHOD.BINARY
            send_metadata = false,
        }
        G_reader_settings:saveSetting("kosync", kosync)
    end
    kosync.custom_server = kosync_url
    G_reader_settings:flush()
    UIManager:show(InfoMessage:new{
        text = T(_("Kavita sync server set to:\n%1\n\nFinish in: open a book → top menu → Progress sync → Register/Login (use your Kavita username, and your API key as the password).\n\nKeep auto-sync OFF and sync manually to avoid overwriting your position. Requires the Progress Sync plugin enabled."), BD.url(kosync_url)),
    })
end

function Kavita:onFlushSettings()
    if self.settings then self.settings:flush() end
end

return Kavita
