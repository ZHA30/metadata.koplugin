local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "i18n/po.lua")
local T = require("ffi/util").template
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local Device = require("device")
local Font = require("ui/font")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local DocSettings = require("docsettings")
local RenderImage = require("ui/renderimage")
local dump = require("dump")
local logger = require("logger")
local MetadataMapper = require("metadata.mapper")
local MetadataRegistry = require("metadata.registry")
local MetadataService = require("metadata.service")
local MetadataSearchFlow = require("metadata.searchflow")
local util = require("util")
local Screen = Device.screen

local PROVIDER_SETTINGS_KEY = "metadata_provider_ids"
local APPLY_COVER_KEY = "metadata_apply_cover"
local COVER_WIDTH_PERCENT_KEY = "metadata_cover_width_percent"
local DETAIL_FONT_SIZE_KEY = "metadata_detail_font_size"
local DEFAULT_COVER_WIDTH_PERCENT = 33
local DEFAULT_DETAIL_FONT_SIZE = 20

local _broadcastCoverChanged
local _applyCurrentMetadataAndCover
local _writeMetadata
local _flushCustomMetadataAtomic

local CUSTOM_METADATA_FILENAME = "custom_metadata.lua"

local function _showSimpleInfo(text)
    UIManager:show(InfoMessage:new{
        text = text,
    })
end

local function _closeWidgetRef(self, key)
    if self[key] then
        UIManager:close(self[key])
        self[key] = nil
    end
end

local function _closeOwnedInfoMessage(self, info_msg)
    if self.info_msg == info_msg then
        UIManager:close(info_msg)
        self.info_msg = nil
    end
end

local function _invalidateRequests(self)
    self.metadata_request_token = (self.metadata_request_token or 0) + 1
end

local function _beginRequest(self)
    if self.metadata_closed then
        return nil
    end
    _invalidateRequests(self)
    return self.metadata_request_token
end

local function _isRequestActive(self, request_token)
    return request_token ~= nil
        and not self.metadata_closed
        and self.metadata_request_token == request_token
end

local function _copyPropsWithoutDisplayTitle(props)
    if not props then
        return nil
    end

    local copied = {}
    for key, value in pairs(props) do
        if key ~= "display_title" then
            copied[key] = value
        end
    end
    return copied
end

local function _copySerializableOriginalProps(book_props)
    if type(book_props) ~= "table" then
        return nil
    end

    local copied = {}
    local allowed_keys = {
        title = true,
        authors = true,
        series = true,
        series_index = true,
        language = true,
        keywords = true,
        description = true,
        pages = true,
    }

    for key, value in pairs(book_props) do
        if key ~= "display_title" and allowed_keys[key] then
            local value_type = type(value)
            if value_type == "string" or value_type == "number" or value_type == "boolean" then
                copied[key] = value
            end
        end
    end

    return next(copied) and copied or nil
end

local function _cleanupInlineCover(self)
    if self.inline_cover_paths then
        for path in pairs(self.inline_cover_paths) do
            os.remove(path)
        end
        self.inline_cover_paths = nil
        self.inline_cover_path = nil
    end
    if self.inline_cover_path then
        os.remove(self.inline_cover_path)
        self.inline_cover_path = nil
    end
end

_flushCustomMetadataAtomic = function(custom_doc_settings, file)
    local sidecar_dirs = custom_doc_settings:getCustomLocationCandidates(file)
    local serialized = dump(custom_doc_settings.data, nil, true)

    for _, sidecar_dir in ipairs(sidecar_dirs) do
        util.makePath(sidecar_dir)
        local target = sidecar_dir .. "/" .. CUSTOM_METADATA_FILENAME
        local temp_target = target .. ".tmp"
        local ok_write, write_err = util.writeToFile(serialized, temp_target, true, true, true)
        if ok_write then
            local ok_rename, rename_err = os.rename(temp_target, target)
            if ok_rename then
                return target
            end
            logger.warn("Metadata: custom metadata rename failed", target, rename_err)
        else
            logger.warn("Metadata: custom metadata temp write failed", temp_target, write_err)
        end
        os.remove(temp_target)
    end
end

local function _closeDetailViewerForSwitch(self)
    if self.detail_viewer then
        self.suppress_detail_cleanup = true
        _closeWidgetRef(self, "detail_viewer")
    end
end

local function _clampNumber(value, default_value, min_value, max_value)
    value = tonumber(value) or default_value
    if value < min_value then
        return min_value
    end
    if value > max_value then
        return max_value
    end
    return value
end

local function _valueText(value)
    if type(value) == "table" then
        return table.concat(value, ", ")
    end
    return value
end

local function _appendMetaLine(lines, label, value)
    local text = _valueText(value)
    if text and #text > 0 then
        table.insert(lines, TextBoxWidget.PTF_BOLD_START .. label .. TextBoxWidget.PTF_BOLD_END .. ": " .. text)
    end
end

local function _appendDisplaySections(lines, display_sections)
    if type(display_sections) ~= "table" or #display_sections == 0 then
        return false
    end

    for section_index, section in ipairs(display_sections) do
        if section_index > 1 then
            table.insert(lines, "")
        end
        if section.title and #section.title > 0 then
            table.insert(lines, TextBoxWidget.PTF_BOLD_START .. section.title .. TextBoxWidget.PTF_BOLD_END)
            table.insert(lines, "────────────────")
        end
        if type(section.lines) == "table" then
            for _, item in ipairs(section.lines) do
                if type(item) == "table" then
                    _appendMetaLine(lines, item.label, item.value)
                else
                    table.insert(lines, tostring(item))
                end
            end
        end
        if section.text and #section.text > 0 then
            table.insert(lines, section.text)
        end
    end

    return true
end

local function _formatMetaText(meta)
    local lines = { TextBoxWidget.PTF_HEADER }
    if _appendDisplaySections(lines, meta.display_sections) then
        return table.concat(lines, "\n")
    end

    _appendMetaLine(lines, _("Title"), meta.title)
    _appendMetaLine(lines, _("Authors"), meta.authors)
    _appendMetaLine(lines, _("Series"), meta.series)
    _appendMetaLine(lines, _("Publisher"), meta.publisher)
    _appendMetaLine(lines, _("Published"), meta.pubdate)
    _appendMetaLine(lines, _("ISBN"), meta.identifiers and meta.identifiers.isbn)
    if meta.rating then
        _appendMetaLine(lines, _("Rating"), T(_("%1 / 10"), meta.rating))
    end
    if meta.keywords and #meta.keywords > 0 then
        _appendMetaLine(lines, _("Tags"), table.concat(meta.keywords, ", "))
    end
    if meta.description and #meta.description > 0 then
        table.insert(lines, "")
        table.insert(lines, "────────────────")
        table.insert(lines, TextBoxWidget.PTF_BOLD_START .. _("Description") .. TextBoxWidget.PTF_BOLD_END)
        table.insert(lines, "────────────────")
        table.insert(lines, meta.description)
    end
    return table.concat(lines, "\n")
end

local function _formatDetailTitle(query, index, total)
    if total <= 1 then
        return query
    end

    local suffix = T(_("%1 (%2/%3)"), "", index, total)
    local title_face = Font:getFace("x_smalltfont")
    local viewer_width = Screen:getWidth() - Screen:scaleBySize(30)
    local icon_size = Screen:scaleBySize(G_defaults:readSetting("DGENERIC_ICON_SIZE") * 0.6)
    local reserved_icon_width = icon_size + Screen:scaleBySize(11)
    local title_width = viewer_width - 2 * Size.padding.large - 2 * reserved_icon_width
    local suffix_width = RenderText:sizeUtf8Text(0, false, title_face, suffix, false).x
    local query_width = RenderText:sizeUtf8Text(0, false, title_face, query, false).x
    local query_max_width = title_width - suffix_width

    if query_width <= query_max_width then
        return query .. suffix
    end
    if query_max_width <= RenderText:getEllipsisWidth(title_face) then
        return suffix
    end
    return RenderText:truncateTextByWidth(query, title_face, query_max_width, false) .. suffix
end

local function _makeDetailState(detail_state, index)
    local results = detail_state.results or {}
    return {
        query = detail_state.query,
        results = results,
        index = index,
        result = results[index],
        cache = detail_state.cache,
    }
end

local function _makeInlineCoverImage(self, meta, index)
    self.inline_cover_path = nil
    local tmp_path = MetadataService:downloadCover(meta, index)
    if not tmp_path then
        return nil
    end

    self.inline_cover_paths = self.inline_cover_paths or {}
    self.inline_cover_paths[tmp_path] = true
    self.inline_cover_path = tmp_path

    local image = {
        title = _("Cover image"),
        caption = meta.title,
        width = 280,
        height = 390,
        bb = nil,
        hi_bb = nil,
        cover_path = tmp_path,
    }
    image.load_bb_func = function(highres)
        local width = highres and 640 or image.width
        local height = highres and 880 or image.height
        local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, tmp_path, false, width, height)
        if ok and bb then
            if highres then
                image.hi_bb = bb
                image.hi_width = width
                image.hi_height = height
            else
                image.bb = bb
            end
        end
    end
    return image
end

_applyCurrentMetadataAndCover = function(self, meta, file, book_props)
    local metadata_ok = _writeMetadata(meta, file, book_props)
    if not metadata_ok then
        return
    end
    if self:shouldApplyCover() and self.inline_cover_path then
        local success = DocSettings:flushCustomCover(file, self.inline_cover_path)
        if success then
            _broadcastCoverChanged(file)
            UIManager:show(InfoMessage:new{
                text = _("Metadata and cover applied"),
            })
        else
            logger.warn("Metadata: cover apply failed", file, self.inline_cover_path)
            UIManager:show(InfoMessage:new{
                text = _("Metadata applied; cover apply failed"),
            })
        end
    else
        UIManager:show(InfoMessage:new{
            text = _("Metadata applied"),
        })
    end
end

--- Try to get original book props from sidecar
local function _getOriginalProps(file)
    local doc_settings = DocSettings:open(file)
    if doc_settings then
        return doc_settings:readSetting("doc_props")
    end
    return nil
end

local function _mergeProps(base_props, custom_props)
    local merged = {}
    if base_props then
        for key, value in pairs(base_props) do
            merged[key] = value
        end
    end
    if custom_props then
        for key, value in pairs(custom_props) do
            merged[key] = value
        end
    end
    if custom_props and custom_props.title then
        merged.display_title = custom_props.title
    elseif merged.title and not merged.display_title then
        merged.display_title = merged.title
    end
    return merged
end

local function _selectUpdatedKey(updated_keys)
    local preferred_keys = { "title", "authors", "series", "keywords", "description", "identifiers" }
    for _, preferred_key in ipairs(preferred_keys) do
        for _, updated_key in ipairs(updated_keys) do
            if updated_key == preferred_key then
                return updated_key
            end
        end
    end
    return updated_keys[1]
end

--- Broadcast one metadata change event after a batch update.
local function _broadcastMetadataChanged(file, updated_props, updated_keys)
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
    UIManager:broadcastEvent(Event:new("BookMetadataChanged", {
        filepath = file,
        doc_props = updated_props,
        metadata_key_updated = _selectUpdatedKey(updated_keys),
        metadata_keys_updated = updated_keys,
    }))
end

_broadcastCoverChanged = function(file)
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
    UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
end

local Metadata = WidgetContainer:extend{
    name = "metadata",
}

MetadataSearchFlow.extend(Metadata, {
    applyCurrentMetadataAndCover = _applyCurrentMetadataAndCover,
    beginRequest = _beginRequest,
    cleanupInlineCover = _cleanupInlineCover,
    closeDetailViewerForSwitch = _closeDetailViewerForSwitch,
    closeOwnedInfoMessage = _closeOwnedInfoMessage,
    closeWidgetRef = _closeWidgetRef,
    formatDetailTitle = _formatDetailTitle,
    formatMetaText = _formatMetaText,
    getOriginalProps = _getOriginalProps,
    invalidateRequests = _invalidateRequests,
    isRequestActive = _isRequestActive,
    makeDetailState = _makeDetailState,
    makeInlineCoverImage = _makeInlineCoverImage,
})

function Metadata:init()
    self.metadata_closed = false
    self.metadata_request_token = self.metadata_request_token or 0

    if self.ui and self.ui.menu and self.ui.menu.registerToMainMenu then
        self.ui.menu:registerToMainMenu(self)
    end
    if self.ui and self.ui.addFileDialogButtons then
        self.ui:addFileDialogButtons("metadata_search", function(file, is_file, book_props)
            if not is_file then
                return
            end
            return {{
                text = _("Search metadata"),
                callback = function()
                    self:startSearch(file, book_props)
                end,
            }}
        end)
    end
end

function Metadata.getEnabledProviderIds(_self)
    local configured = G_reader_settings:readSetting(PROVIDER_SETTINGS_KEY)
    if type(configured) == "table" and #configured > 0 then
        return configured
    end

    local ids = {}
    for _, provider in ipairs(MetadataRegistry:getAll()) do
        table.insert(ids, provider.id)
    end
    return ids
end

function Metadata:isProviderEnabled(provider_id)
    for _, id in ipairs(self:getEnabledProviderIds()) do
        if id == provider_id then
            return true
        end
    end
    return false
end

function Metadata:getEnabledProviders()
    return MetadataRegistry:getByIds(self:getEnabledProviderIds())
end

function Metadata:getSearchProviderId(enabled_providers)
    enabled_providers = enabled_providers or self:getEnabledProviders()
    local current = self.search_provider_id
    if current then
        for _, provider in ipairs(enabled_providers) do
            if provider.id == current then
                return current
            end
        end
    end
    return enabled_providers[1] and enabled_providers[1].id or nil
end

function Metadata:setProviderEnabled(provider_id, enabled)
    local selected = {}
    local seen = {}

    for _, id in ipairs(self:getEnabledProviderIds()) do
        if id ~= provider_id then
            table.insert(selected, id)
            seen[id] = true
        end
    end
    if enabled and not seen[provider_id] then
        table.insert(selected, provider_id)
    end
    if #selected == 0 then
        UIManager:show(InfoMessage:new{
            text = _("At least one source must be enabled"),
        })
        return false
    end

    G_reader_settings:saveSetting(PROVIDER_SETTINGS_KEY, selected)
    return true
end

function Metadata.getCoverWidthPercent(_self)
    return _clampNumber(
        G_reader_settings:readSetting(COVER_WIDTH_PERCENT_KEY, DEFAULT_COVER_WIDTH_PERCENT),
        DEFAULT_COVER_WIDTH_PERCENT,
        15,
        50
    )
end

function Metadata.getDetailFontSize(_self)
    return _clampNumber(
        G_reader_settings:readSetting(DETAIL_FONT_SIZE_KEY, DEFAULT_DETAIL_FONT_SIZE),
        DEFAULT_DETAIL_FONT_SIZE,
        12,
        30
    )
end

function Metadata.shouldApplyCover(_self)
    return G_reader_settings:nilOrTrue(APPLY_COVER_KEY)
end

function Metadata:providerMenuItems()
    local items = {}
    local providers = MetadataRegistry:getAll()
    for provider_pos = 1, #providers do
        local provider = providers[provider_pos]
        local item = {
            text = provider.name,
            checked_func = function()
                return self:isProviderEnabled(provider.id)
            end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                self:setProviderEnabled(provider.id, not self:isProviderEnabled(provider.id))
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end,
        }

        if provider.id == "google" and provider.getApiKey and provider.setApiKey then
            item.hold_callback = function(touchmenu_instance)
                local dialog
                dialog = InputDialog:new{
                    title = _("Set Google Books API key"),
                    input = provider:getApiKey() or "",
                    input_hint = _("Leave empty to clear"),
                    buttons = {
                        {
                            {
                                text = _("Cancel"),
                                id = "close",
                                callback = function()
                                    UIManager:close(dialog)
                                end,
                            },
                            {
                                text = _("Clear"),
                                callback = function()
                                    provider:setApiKey("")
                                    UIManager:close(dialog)
                                    if touchmenu_instance then
                                        touchmenu_instance:updateItems()
                                    end
                                    _showSimpleInfo(_("Google Books API key cleared"))
                                end,
                            },
                            {
                                text = _("Set"),
                                callback = function()
                                    provider:setApiKey(dialog:getInputText() or "")
                                    UIManager:close(dialog)
                                    if touchmenu_instance then
                                        touchmenu_instance:updateItems()
                                    end
                                    if provider:hasApiKey() then
                                        _showSimpleInfo(_("Google Books API key saved"))
                                    else
                                        _showSimpleInfo(_("Google Books API key cleared"))
                                    end
                                end,
                            },
                        },
                    },
                }
                UIManager:show(dialog)
                dialog:onShowKeyboard()
            end
            item.help_text = _("Long-press to set Google Books API key")
        end

        table.insert(items, item)
    end
    return items
end

function Metadata:configurationMenuItems()
    return {
        {
            text = _("Apply cover with metadata"),
            checked_func = function()
                return self:shouldApplyCover()
            end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                G_reader_settings:flipNilOrTrue(APPLY_COVER_KEY)
                if touchmenu_instance then
                    touchmenu_instance:updateItems()
                end
            end,
        },
        {
            text_func = function()
                return T(_("Cover width: %1"), tostring(self:getCoverWidthPercent()) .. "%")
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Cover width"),
                    value = self:getCoverWidthPercent(),
                    value_min = 15,
                    value_max = 50,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "%",
                    ok_text = _("Set"),
                    default_value = DEFAULT_COVER_WIDTH_PERCENT,
                    callback = function(spin)
                        G_reader_settings:saveSetting(COVER_WIDTH_PERCENT_KEY, spin.value)
                        if touchmenu_instance then
                            touchmenu_instance:updateItems()
                        end
                    end,
                })
            end,
        },
        {
            text_func = function()
                return T(_("Detail font size: %1"), self:getDetailFontSize())
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Detail font size"),
                    value = self:getDetailFontSize(),
                    value_min = 12,
                    value_max = 30,
                    value_step = 1,
                    value_hold_step = 2,
                    ok_text = _("Set"),
                    default_value = DEFAULT_DETAIL_FONT_SIZE,
                    callback = function(spin)
                        G_reader_settings:saveSetting(DETAIL_FONT_SIZE_KEY, spin.value)
                        if touchmenu_instance then
                            touchmenu_instance:updateItems()
                        end
                    end,
                })
            end,
        },
    }
end

function Metadata:addToMainMenu(menu_items)
    menu_items.metadata = {
        text = _("Metadata"),
        sorting_hint = "more_tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("Sources"),
                    sub_item_table_func = function()
                        return self:providerMenuItems()
                    end,
                },
                {
                    text = _("Configuration"),
                    sub_item_table_func = function()
                        return self:configurationMenuItems()
                    end,
                },
            }
        end,
    }
end

function Metadata:stopPlugin()
    self.metadata_closed = true
    _invalidateRequests(self)
    if self.ui and self.ui.removeFileDialogButtons then
        self.ui:removeFileDialogButtons("metadata_search")
    end
    _closeWidgetRef(self, "search_dialog")
    _closeWidgetRef(self, "info_msg")
    _closeWidgetRef(self, "results_dialog")
    _closeWidgetRef(self, "detail_viewer")
    _cleanupInlineCover(self)
end

function Metadata:onCloseWidget()
    if not (self.ui and self.ui.tearing_down) then
        return
    end
    self.metadata_closed = true
    _invalidateRequests(self)
    _closeWidgetRef(self, "search_dialog")
    _closeWidgetRef(self, "info_msg")
    _closeWidgetRef(self, "results_dialog")
    _closeWidgetRef(self, "detail_viewer")
    _cleanupInlineCover(self)
end

--- Write custom metadata to sidecar
_writeMetadata = function(meta, file, book_props)
    local original_props = _copyPropsWithoutDisplayTitle(_getOriginalProps(file))
        or _copySerializableOriginalProps(book_props)

    local new_custom_props, updated_keys = MetadataMapper.toCustomProps(meta)

    if next(new_custom_props) == nil then
        UIManager:show(InfoMessage:new{
            text = _("No metadata to apply"),
        })
        return
    end

    local custom_metadata_file = DocSettings:findCustomMetadataFile(file)
    local custom_doc_settings = custom_metadata_file
        and DocSettings.openSettingsFile(custom_metadata_file)
        or DocSettings.openSettingsFile()
    local custom_props = custom_doc_settings:readSetting("custom_props", {})
    if type(custom_props) ~= "table" then
        custom_props = {}
    end
    for key, value in pairs(new_custom_props) do
        custom_props[key] = value
    end
    local ok_save, save_err = pcall(function()
        custom_doc_settings:saveSetting("custom_props", custom_props)
        if custom_metadata_file == nil and original_props then
            custom_doc_settings:saveSetting("doc_props", original_props)
        end
    end)
    if not ok_save then
        logger.warn("Metadata: metadata saveSetting failed", file, save_err)
        UIManager:show(InfoMessage:new{
            text = _("Metadata apply failed"),
        })
        return false
    end

    local ok, written_custom_metadata_file = pcall(function()
        return _flushCustomMetadataAtomic(custom_doc_settings, file)
    end)
    if not ok or not written_custom_metadata_file then
        logger.warn(
            "Metadata: metadata apply failed",
            file,
            custom_metadata_file or "new custom metadata",
            ok and "atomic flush returned false" or written_custom_metadata_file
        )
        UIManager:show(InfoMessage:new{
            text = _("Metadata apply failed"),
        })
        return false
    end

    local persisted_custom_props = DocSettings
        .openSettingsFile(written_custom_metadata_file)
        :readSetting("custom_props")
    if type(persisted_custom_props) ~= "table" or next(persisted_custom_props) == nil then
        logger.warn("Metadata: persisted custom metadata missing custom_props", file, written_custom_metadata_file)
        UIManager:show(InfoMessage:new{
            text = _("Metadata apply failed"),
        })
        return false
    end

    local updated_props = _mergeProps(book_props or original_props, persisted_custom_props)
    if book_props then
        for key, value in pairs(updated_props) do
            book_props[key] = value
        end
    end
    _broadcastMetadataChanged(file, updated_props, updated_keys)
    return true
end

return Metadata
