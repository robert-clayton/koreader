--[[
KavitaMosaic: cover-grid rendering for KavitaBrowser.

Provides drop-in Menu methods (_recalculateDimen, _updateItemsBuildUI) plus a
mosaic item widget. Grid layout math is adapted from KOReader's MosaicMenu, but
each tile sources its cover from our remote CoverCache (ImageWidget from a
cached file), and falls back to a clean text tile for navigation/cover-less
entries. Returned as a table; KavitaBrowser installs the methods as its own.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local FrameContainer = require("ui/widget/container/framecontainer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UnderlineContainer = require("ui/widget/container/underlinecontainer")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local UIManager = require("ui/uimanager")
local FFIUtil = require("ffi/util")
local Screen = require("device").screen
local Menu = require("ui/widget/menu")
local getMenuText = Menu.getMenuText

-- ---- mosaic tile -----------------------------------------------------------

local KavitaMosaicItem = InputContainer:extend{
    entry = nil,   -- item_table entry (has .kavita)
    menu = nil,
    width = nil,
    height = nil,
}

function KavitaMosaicItem:init()
    self.dimen = self.dimen or Geom:new{ w = self.width, h = self.height }
    self.ges_events = {
        TapSelect  = { GestureRange:new{ ges = "tap",  range = self.dimen } },
        HoldSelect = { GestureRange:new{ ges = "hold", range = self.dimen } },
    }
    local underline_h = Size.line.focus_indicator
    local underline_pad = Size.padding.tiny
    self._underline_container = UnderlineContainer:new{
        vertical_align = "top",
        padding = underline_pad,
        dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height + underline_h + underline_pad },
        linesize = underline_h,
    }
    self[1] = self._underline_container
    self:update()
end

function KavitaMosaicItem:_textTile(dimen, border_size, it)
    local pad = Size.padding.small
    local inner_w = dimen.w - 2 * border_size - 2 * pad
    local inner_h = dimen.h - 2 * border_size - 2 * pad
    local title = (it and it.title) or self.text or "?"
    local has_author = it and it.author and it.author ~= ""
    local vgroup = VerticalGroup:new{ align = "center" }
    table.insert(vgroup, TextBoxWidget:new{
        text = title,
        face = Font:getFace("cfont", 19),
        width = inner_w,
        alignment = "center",
        bold = it and it.is_nav or false,
        height = has_author and math.floor(inner_h * 0.72) or inner_h,
        height_adjust = true,
        height_overflow_show_ellipsis = true,
    })
    if has_author then
        table.insert(vgroup, VerticalSpan:new{ width = pad })
        table.insert(vgroup, TextBoxWidget:new{
            text = it.author,
            face = Font:getFace("cfont", 13),
            width = inner_w,
            alignment = "center",
            height = math.floor(inner_h * 0.22),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        })
    end
    return CenterContainer:new{
        dimen = dimen,
        FrameContainer:new{
            width = dimen.w,
            height = dimen.h,
            margin = 0,
            padding = pad,
            bordersize = border_size,
            radius = it and it.is_nav and Screen:scaleBySize(8) or nil,
            CenterContainer:new{ dimen = Geom:new{ w = inner_w, h = inner_h }, vgroup },
        },
    }
end

function KavitaMosaicItem:update()
    local dimen = Geom:new{ w = self.width, h = self.height }
    local border_size = Size.border.thin
    local it = self.entry.kavita
    local widget

    -- IMPORTANT: never download here (would freeze the UI). Only use a cover
    -- that is already on disk; uncached ones are flagged pending and fetched
    -- by a background subprocess (see _startCoverLoading).
    local cover_url = it and (it.thumbnail or it.image)
    local cover_file = self._cover_path
    if not cover_file and cover_url and self.menu.cover_cache then
        cover_file = self.menu.cover_cache:cachedFile(cover_url)
        if cover_file then self._cover_path = cover_file end -- cache to avoid re-stat storms
    end
    if cover_file then
        self.cover_pending = false
        local image = ImageWidget:new{
            file = cover_file,
            width = dimen.w - 2 * border_size,
            height = dimen.h - 2 * border_size,
            scale_factor = 0, -- fit within, keep aspect
            file_do_cache = false, -- don't pin the full-res source in the shared 8 MiB ImageCache
        }
        widget = CenterContainer:new{
            dimen = dimen,
            FrameContainer:new{
                margin = 0, padding = 0, bordersize = border_size,
                image,
            },
        }
        self.menu._has_cover_images = true
        self._has_cover_image = true
    else
        if cover_url then
            self.cover_pending = true
            self.cover_url = cover_url
        end
        widget = self:_textTile(dimen, border_size, it)
    end

    if self._underline_container[1] then
        self._underline_container[1]:free()
    end
    self._underline_container[1] = widget
end

function KavitaMosaicItem:onTapSelect()
    self.menu:onMenuSelect(self.entry)
    return true
end
function KavitaMosaicItem:onHoldSelect()
    self.menu:onMenuHold(self.entry)
    return true
end
function KavitaMosaicItem:onFocus()
    self._underline_container.color = Blitbuffer.COLOR_BLACK
    return true
end
function KavitaMosaicItem:onUnfocus()
    self._underline_container.color = Blitbuffer.COLOR_WHITE
    return true
end

-- ---- Menu method overrides -------------------------------------------------

local KavitaMosaic = {}

function KavitaMosaic:_recalculateDimen()
    self.portrait_mode = Screen:getWidth() <= Screen:getHeight()
    self.nb_cols = self.portrait_mode and (self.nb_cols_portrait or 3) or (self.nb_cols_landscape or 4)
    self.nb_rows = self.portrait_mode and (self.nb_rows_portrait or 3) or (self.nb_rows_landscape or 2)
    self.perpage = self.nb_rows * self.nb_cols
    self.page_num = math.ceil(#self.item_table / self.perpage)
    if self.page_num > 0 and self.page > self.page_num then self.page = self.page_num end

    self.others_height = 0
    if self.title_bar then
        if not self.is_borderless then self.others_height = self.others_height + 2 end
        if not self.no_title then self.others_height = self.others_height + self.title_bar.dimen.h end
        if self.page_info then self.others_height = self.others_height + self.page_info:getSize().h end
    end

    self.item_margin = Screen:scaleBySize(10)
    self.item_height = math.floor((self.inner_dimen.h - self.others_height - (1 + self.nb_rows) * self.item_margin) / self.nb_rows)
    self.item_width = math.floor((self.inner_dimen.w - (1 + self.nb_cols) * self.item_margin) / self.nb_cols)
    self.item_dimen = Geom:new{ x = 0, y = 0, w = self.item_width, h = self.item_height }
end

function KavitaMosaic:_updateItemsBuildUI()
    local idx_offset = (self.page - 1) * self.perpage
    local line_layout = {}
    local select_number
    local cur_row
    for idx = 1, self.perpage do
        local index = idx_offset + idx
        local entry = self.item_table[index]
        if entry == nil then break end
        entry.idx = index
        if index == self.itemnumber then select_number = idx end

        if idx % self.nb_cols == 1 or self.nb_cols == 1 then -- new row
            if idx > 1 then table.insert(self.layout, line_layout) end
            line_layout = {}
            table.insert(self.item_group, VerticalSpan:new{ width = self.item_margin })
            cur_row = HorizontalGroup:new{}
            local container = self._do_center_partial_rows and CenterContainer or LeftContainer
            table.insert(self.item_group, container:new{
                dimen = Geom:new{ w = self.inner_dimen.w, h = self.item_height },
                cur_row,
            })
            table.insert(cur_row, HorizontalSpan:new{ width = self.item_margin })
        end

        local item_tmp = KavitaMosaicItem:new{
            height = self.item_height,
            width = self.item_width,
            entry = entry,
            text = getMenuText(entry),
            show_parent = self.show_parent,
            dimen = self.item_dimen:copy(),
            menu = self,
        }
        table.insert(cur_row, item_tmp)
        table.insert(cur_row, HorizontalSpan:new{ width = self.item_margin })
        table.insert(line_layout, item_tmp)

        if item_tmp.cover_pending then
            table.insert(self.items_to_update, item_tmp)
        end
    end
    table.insert(self.layout, line_layout)
    table.insert(self.item_group, VerticalSpan:new{ width = self.item_margin })
    return select_number
end

-- Trimmed mosaic updateItems (stock Menu:updateItems builds a list inline and
-- never calls _updateItemsBuildUI; CoverMenu's full version is BookInfoManager-
-- specific). This drives our grid: recalc dimens first, then build the UI.
function KavitaMosaic:updateItems(select_number, no_recalculate_dimen)
    local old_dimen = self.dimen and self.dimen:copy()
    self.layout = {}
    self.item_group:clear()
    -- reset background cover-loading state for this page
    self.items_to_update = {}
    self._cover_done_sweeps = nil
    if self._cover_update_action then
        UIManager:unschedule(self._cover_update_action)
        self._cover_update_action = nil
    end
    -- Pace GC on the low-RAM e-ink device (covers are heavy); deferred so it
    -- doesn't stall the draw.
    KavitaMosaic._gc_counter = (KavitaMosaic._gc_counter or 0) + 1
    if KavitaMosaic._gc_counter >= 8 then
        KavitaMosaic._gc_counter = 0
        UIManager:scheduleIn(0.2, function() collectgarbage(); collectgarbage() end)
    end
    if not no_recalculate_dimen then
        self:_recalculateDimen()
    end
    if self.page_info then self.page_info:resetLayout() end
    if self.return_button then self.return_button:resetLayout() end
    if self.content_group then self.content_group:resetLayout() end

    self._has_cover_images = false
    select_number = self:_updateItemsBuildUI() or select_number

    self:updatePageInfo(select_number)
    Menu.mergeTitleBarIntoLayout(self)

    self.show_parent.dithered = self._has_cover_images
    UIManager:setDirty(self.show_parent, function()
        local refresh_dimen = old_dimen and old_dimen:combine(self.dimen) or self.dimen
        return "ui", refresh_dimen, self.show_parent.dithered
    end)

    if self.path_items then
        self.path_items[self.path] = (self.page - 1) * self.perpage + (select_number or 1)
    end

    -- Kick off background cover downloads for this page's pending tiles.
    self:_startCoverLoading()
end

-- Poll the on-disk cache and swap each placeholder tile for its cover as the
-- background downloader (started once per feed by KavitaBrowser:_prefetchCovers)
-- writes it. Non-blocking; downloads happen in the forked subprocess.
function KavitaMosaic:_startCoverLoading()
    local pending = self.items_to_update
    if not pending or #pending == 0 then return end

    self._cover_update_action = function()
        local still_pending = {}
        for _, item in ipairs(self.items_to_update) do
            if item.cover_url and self.cover_cache:cachedFile(item.cover_url) then
                item:update() -- now renders the real cover
                self.show_parent.dithered = item._has_cover_image
                UIManager:setDirty(self.show_parent, function()
                    return "ui", item[1].dimen, self.show_parent.dithered
                end)
            else
                table.insert(still_pending, item)
            end
        end
        self.items_to_update = still_pending

        local child_done = (not self._cover_pid) or FFIUtil.isSubProcessDone(self._cover_pid)
        if child_done then self._cover_pid = nil end

        if #self.items_to_update == 0 then
            self._cover_update_action = nil
            self._cover_done_sweeps = nil
        elseif child_done then
            -- child finished; sweep a couple more times for stragglers, then give
            -- up so failed downloads simply stay as text tiles (no infinite loop).
            self._cover_done_sweeps = (self._cover_done_sweeps or 0) + 1
            if self._cover_done_sweeps <= 2 then
                UIManager:scheduleIn(0.3, self._cover_update_action)
            else
                self._cover_update_action = nil
                self._cover_done_sweeps = nil
            end
        else
            UIManager:scheduleIn(0.6, self._cover_update_action)
        end
    end
    UIManager:scheduleIn(0.5, self._cover_update_action)
end

KavitaMosaic.KavitaMosaicItem = KavitaMosaicItem
return KavitaMosaic
