local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "i18n/po.lua")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local MetadataCoverApply = require("metadata.cover_apply")
local MetadataDetailFormat = require("metadata.detail_format")
local MetadataMenu = require("metadata.menu")
local MetadataSearchFlow = require("metadata.searchflow")
local MetadataSettings = require("metadata.settings")
local MetadataWriter = require("metadata.writer")

local function closeWidgetRef(self, key)
    if self[key] then
        UIManager:close(self[key])
        self[key] = nil
    end
end

local function closeOwnedInfoMessage(self, info_msg)
    if self.info_msg == info_msg then
        UIManager:close(info_msg)
        self.info_msg = nil
    end
end

local function invalidateRequests(self)
    self.metadata_request_token = (self.metadata_request_token or 0) + 1
end

local function beginRequest(self)
    if self.metadata_closed then
        return nil
    end
    invalidateRequests(self)
    return self.metadata_request_token
end

local function isRequestActive(self, request_token)
    return request_token ~= nil
        and not self.metadata_closed
        and self.metadata_request_token == request_token
end

local function closeDetailViewerForSwitch(self)
    if self.detail_viewer then
        self.suppress_detail_cleanup = true
        closeWidgetRef(self, "detail_viewer")
    end
end

local Metadata = WidgetContainer:extend{
    name = "metadata",
}

MetadataSearchFlow.extend(Metadata, {
    applyCurrentMetadataAndCover = MetadataCoverApply.applyCurrentMetadataAndCover,
    beginRequest = beginRequest,
    cleanupInlineCover = MetadataCoverApply.cleanupInlineCover,
    closeDetailViewerForSwitch = closeDetailViewerForSwitch,
    closeOwnedInfoMessage = closeOwnedInfoMessage,
    closeWidgetRef = closeWidgetRef,
    formatDetailTitle = MetadataDetailFormat.formatDetailTitle,
    formatMetaText = MetadataDetailFormat.formatMetaText,
    getCoverWidthPercent = MetadataSettings.getCoverWidthPercent,
    getDetailFontSize = MetadataSettings.getDetailFontSize,
    getEnabledProviderIds = MetadataSettings.getEnabledProviderIds,
    getEnabledProviders = MetadataSettings.getEnabledProviders,
    getOriginalProps = MetadataWriter.getOriginalProps,
    getSearchProviderId = MetadataSettings.getSearchProviderId,
    invalidateRequests = invalidateRequests,
    isRequestActive = isRequestActive,
    makeDetailState = MetadataDetailFormat.makeDetailState,
    makeInlineCoverImage = MetadataCoverApply.makeInlineCoverImage,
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

function Metadata.addToMainMenu(_self, menu_items)
    menu_items.metadata = {
        text = _("Metadata"),
        sorting_hint = "more_tools",
        sub_item_table_func = function()
            return {
                {
                    text = _("Sources"),
                    sub_item_table_func = function()
                        return MetadataMenu.providerMenuItems()
                    end,
                },
                {
                    text = _("Configuration"),
                    sub_item_table_func = function()
                        return MetadataMenu.configurationMenuItems()
                    end,
                },
            }
        end,
    }
end

function Metadata:stopPlugin()
    self.metadata_closed = true
    invalidateRequests(self)
    if self.ui and self.ui.removeFileDialogButtons then
        self.ui:removeFileDialogButtons("metadata_search")
    end
    closeWidgetRef(self, "search_dialog")
    closeWidgetRef(self, "info_msg")
    closeWidgetRef(self, "results_dialog")
    closeWidgetRef(self, "detail_viewer")
    MetadataCoverApply.cleanupInlineCover(self)
end

function Metadata:onCloseWidget()
    if not (self.ui and self.ui.tearing_down) then
        return
    end
    self.metadata_closed = true
    invalidateRequests(self)
    closeWidgetRef(self, "search_dialog")
    closeWidgetRef(self, "info_msg")
    closeWidgetRef(self, "results_dialog")
    closeWidgetRef(self, "detail_viewer")
    MetadataCoverApply.cleanupInlineCover(self)
end

function Metadata:deletePluginSettings() -- luacheck: no unused args
    MetadataSettings.deletePluginSettings()
end

return Metadata
