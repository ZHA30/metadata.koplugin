local _ = require("metadata.i18n")
local T = require("ffi/util").template
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local MetadataProviders = require("metadata.providers")
local Settings = require("metadata.settings")
local UIManager = require("ui/uimanager")

local Menu = {}

local menu_orders = {
    ["ui/elements/filemanager_menu_order"] = "file_search_results",
    ["ui/elements/reader_menu_order"] = "find_book_in_calibre_catalog",
}

function Menu.installMenuEntry()
    for module, anchor in pairs(menu_orders) do
        local search_order = require(module).search
        local present = false
        local position
        for index, id in ipairs(search_order) do
            if id == "metadata" then present = true end
            if id == anchor then position = index + 1 end
        end
        if not present and position then
            table.insert(search_order, position, "metadata")
        end
    end
end

function Menu.removeMenuEntry()
    for module in pairs(menu_orders) do
        local search_order = require(module).search
        for index, id in ipairs(search_order) do
            if id == "metadata" then
                table.remove(search_order, index)
                break
            end
        end
    end
end

local function showSimpleInfo(text)
    UIManager:show(InfoMessage:new{
        text = text,
    })
end

local function updateMenu(touchmenu_instance)
    if touchmenu_instance then
        touchmenu_instance:updateItems()
    end
end

local function showGoogleApiKeyDialog(provider, touchmenu_instance)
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
                        updateMenu(touchmenu_instance)
                        showSimpleInfo(_("Google Books API key cleared"))
                    end,
                },
                {
                    text = _("Set"),
                    callback = function()
                        provider:setApiKey(dialog:getInputText() or "")
                        UIManager:close(dialog)
                        updateMenu(touchmenu_instance)
                        if provider:hasApiKey() then
                            showSimpleInfo(_("Google Books API key saved"))
                        else
                            showSimpleInfo(_("Google Books API key cleared"))
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Menu.providerMenuItems()
    local items = {}
    local providers = MetadataProviders:getAll()
    for provider_pos = 1, #providers do
        local provider = providers[provider_pos]
        local item = {
            text = provider.name,
            checked_func = function()
                return Settings.isProviderEnabled(provider.id)
            end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                local ok = Settings.setProviderEnabled(provider.id, not Settings.isProviderEnabled(provider.id))
                if not ok then
                    UIManager:show(InfoMessage:new{
                        text = _("At least one source must be enabled"),
                    })
                end
                updateMenu(touchmenu_instance)
            end,
        }

        if provider.id == "google" and provider.getApiKey and provider.setApiKey then
            item.hold_callback = function(touchmenu_instance)
                showGoogleApiKeyDialog(provider, touchmenu_instance)
            end
            item.help_text = _("Long-press to set Google Books API key")
        end

        table.insert(items, item)
    end
    return items
end

function Menu.configurationMenuItems()
    return {
        {
            text = _("Apply cover with metadata"),
            checked_func = function()
                return Settings.shouldApplyCover()
            end,
            check_callback_updates_menu = true,
            callback = function(touchmenu_instance)
                Settings.flipApplyCover()
                updateMenu(touchmenu_instance)
            end,
        },
        {
            text_func = function()
                return T(_("Cover width: %1"), tostring(Settings.getCoverWidthPercent()) .. "%")
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Cover width"),
                    value = Settings.getCoverWidthPercent(),
                    value_min = 15,
                    value_max = 50,
                    value_step = 1,
                    value_hold_step = 5,
                    unit = "%",
                    ok_text = _("Set"),
                    default_value = Settings.DEFAULT_COVER_WIDTH_PERCENT,
                    callback = function(spin)
                        Settings.setCoverWidthPercent(spin.value)
                        updateMenu(touchmenu_instance)
                    end,
                })
            end,
        },
        {
            text_func = function()
                return T(_("Detail font size: %1"), Settings.getDetailFontSize())
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                UIManager:show(SpinWidget:new{
                    title_text = _("Detail font size"),
                    value = Settings.getDetailFontSize(),
                    value_min = 12,
                    value_max = 30,
                    value_step = 1,
                    value_hold_step = 2,
                    ok_text = _("Set"),
                    default_value = Settings.DEFAULT_DETAIL_FONT_SIZE,
                    callback = function(spin)
                        Settings.setDetailFontSize(spin.value)
                        updateMenu(touchmenu_instance)
                    end,
                })
            end,
        },
    }
end

return Menu
