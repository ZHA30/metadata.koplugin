local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "i18n/po.lua")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local MetadataMenu = require("metadata.menu")
local MetadataSearchFlow = require("metadata.searchflow")
local MetadataSettings = require("metadata.settings")

local Metadata = WidgetContainer:extend{
    name = "metadata",
}

MetadataSearchFlow.attach(Metadata)

function Metadata:init()
    self.metadata_closed = false
    self.metadata_request_token = self.metadata_request_token or 0

    if self.ui and self.ui.menu and self.ui.menu.registerToMainMenu then
        MetadataMenu.installMenuEntry()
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
                    local UIManager = require("ui/uimanager")
                    UIManager:close(UIManager:getTopmostVisibleWidget())
                    self:startSearch(file, book_props)
                end,
            }}
        end)
    end
end

function Metadata.addToMainMenu(_self, menu_items)
    menu_items.metadata = {
        text = _("Metadata"),
        sorting_hint = "search",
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
    self:invalidateMetadataRequests()
    if self.ui and self.ui.removeFileDialogButtons then
        self.ui:removeFileDialogButtons("metadata_search")
    end
    self:cleanupMetadataSession()
    MetadataMenu.removeMenuEntry()
end

function Metadata:onCloseWidget()
    if not (self.ui and self.ui.tearing_down) then
        return
    end
    self.metadata_closed = true
    self:invalidateMetadataRequests()
    self:cleanupMetadataSession()
end

function Metadata:deletePluginSettings() -- luacheck: no unused args
    MetadataSettings.deletePluginSettings()
end

return Metadata
