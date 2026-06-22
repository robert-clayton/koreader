--[[
Kavita plugin: entry point.

Presents the Kavita cover browser as the home screen (Kavita-first, while the
stock file manager stays reachable), registers a file-manager menu, and holds
server settings.
--]]

local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local KavitaApi = require("kavitaapi")
local KavitaBrowser = require("kavitabrowser")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

-- Default to the user's server for this build; editable in the menu.
local DEFAULT_OPDS = "http://kavita.ziru.link/api/opds/REDACTED_API_KEY"

-- Process-lifetime guard: auto-open only once at app startup, not every time
-- the file manager is (re)instantiated (e.g. after closing a book).
local did_autostart = false

local Kavita = WidgetContainer:extend{
    name = "kavita",
    settings_file = DataStorage:getSettingsDir() .. "/kavita.lua",
}

function Kavita:init()
    self.settings = LuaSettings:open(self.settings_file)
    self.server_url = self.settings:readSetting("server_url", DEFAULT_OPDS)

    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end

    -- Kavita-first home: open the browser once at startup (file-manager context)
    -- when enabled (default on). KAVITA_AUTOSTART=1 forces it (dev/screenshots).
    local force = os.getenv("KAVITA_AUTOSTART") == "1" -- dev/screenshots: any context
    local enabled = self.settings:nilOrTrue("autostart")
    local in_fm = not (self.ui and self.ui.document)
    if not did_autostart and (force or (enabled and in_fm)) then
        did_autostart = true
        UIManager:nextTick(function() self:showBrowser() end)
    end
end

function Kavita:addToMainMenu(menu_items)
    if self.ui.document then return end -- file-manager menu only
    menu_items.kavita = {
        text = _("Kavita"),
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
        },
    }
end

-- Pre-fill KOReader's Progress Sync (kosync) with Kavita's sync endpoint, which
-- is the OPDS URL with /api/opds/ swapped for /api/koreader/ (same API key).
-- Works for downloaded EPUB/PDF/CBZ. Leaves auto-sync off (manual recommended).
function Kavita:setupProgressSync()
    local kosync_url = self.server_url:gsub("/api/opds/", "/api/koreader/")
    if kosync_url == self.server_url then
        UIManager:show(InfoMessage:new{
            text = _("Could not derive the Kavita sync URL from the server URL.\nExpected a .../api/opds/<key> address."),
        })
        return
    end
    local kosync = G_reader_settings:readSetting("kosync", {})
    kosync.custom_server = kosync_url
    G_reader_settings:flush()
    UIManager:show(InfoMessage:new{
        text = T(_("Kavita progress-sync server set to:\n%1\n\nTo finish, open any book, then: top menu → Progress sync → Register/Login — use your Kavita username, and your API key as the password.\n\nTip: keep auto-sync OFF and sync manually to avoid overwriting your position. Requires the Progress Sync plugin enabled."), kosync_url),
    })
end

function Kavita:showBrowser()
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
    -- Dev hook: KAVITA_START_URL lets the screenshot harness jump to any feed.
    local start_url = os.getenv("KAVITA_START_URL")
    if start_url and start_url ~= "" then
        self.browser:openUrl(start_url, _("Kavita"))
    else
        self.browser:openUrl(self.server_url, _("Kavita"))
    end
end

function Kavita:editServerUrl()
    local dialog
    dialog = InputDialog:new{
        title = _("Kavita OPDS URL"),
        input = self.server_url,
        input_hint = "http://host/api/opds/<apikey>",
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
                    if v and v ~= "" then
                        self.server_url = v
                        self.settings:saveSetting("server_url", v)
                        self.settings:flush()
                    end
                    UIManager:close(dialog)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Kavita:onFlushSettings()
    if self.settings then self.settings:flush() end
end

return Kavita
