local MetadataProviders = require("metadata.providers")

local Settings = {}

local PROVIDER_SETTINGS_KEY = "metadata_provider_ids"
local APPLY_COVER_KEY = "metadata_apply_cover"
local COVER_WIDTH_PERCENT_KEY = "metadata_cover_width_percent"
local DETAIL_FONT_SIZE_KEY = "metadata_detail_font_size"
local GOOGLE_API_KEY_SETTINGS_KEY = "metadata_google_api_key"

local SETTINGS_KEYS = {
    PROVIDER_SETTINGS_KEY,
    APPLY_COVER_KEY,
    COVER_WIDTH_PERCENT_KEY,
    DETAIL_FONT_SIZE_KEY,
    GOOGLE_API_KEY_SETTINGS_KEY,
}

Settings.DEFAULT_COVER_WIDTH_PERCENT = 33
Settings.DEFAULT_DETAIL_FONT_SIZE = 20

local function clampNumber(value, default_value, min_value, max_value)
    value = tonumber(value) or default_value
    if value < min_value then
        return min_value
    end
    if value > max_value then
        return max_value
    end
    return value
end

function Settings.getEnabledProviderIds()
    local configured = G_reader_settings:readSetting(PROVIDER_SETTINGS_KEY)
    if type(configured) == "table" and #configured > 0 then
        return configured
    end

    local ids = {}
    local providers = MetadataProviders:getAll()
    for provider_index = 1, #providers do
        table.insert(ids, providers[provider_index].id)
    end
    return ids
end

function Settings.isProviderEnabled(provider_id)
    local enabled_ids = Settings.getEnabledProviderIds()
    for id_index = 1, #enabled_ids do
        if enabled_ids[id_index] == provider_id then
            return true
        end
    end
    return false
end

function Settings.getEnabledProviders()
    return MetadataProviders:getByIds(Settings.getEnabledProviderIds())
end

function Settings.getSearchProviderId(current, enabled_providers)
    enabled_providers = enabled_providers or Settings.getEnabledProviders()
    if current then
        for provider_index = 1, #enabled_providers do
            if enabled_providers[provider_index].id == current then
                return current
            end
        end
    end
    return enabled_providers[1] and enabled_providers[1].id or nil
end

function Settings.setProviderEnabled(provider_id, enabled)
    local selected = {}
    local seen = {}
    local enabled_ids = Settings.getEnabledProviderIds()

    for id_index = 1, #enabled_ids do
        local id = enabled_ids[id_index]
        if id ~= provider_id then
            table.insert(selected, id)
            seen[id] = true
        end
    end
    if enabled and not seen[provider_id] then
        table.insert(selected, provider_id)
    end
    if #selected == 0 then
        return false
    end

    G_reader_settings:saveSetting(PROVIDER_SETTINGS_KEY, selected)
    return true
end

function Settings.getCoverWidthPercent()
    return clampNumber(
        G_reader_settings:readSetting(COVER_WIDTH_PERCENT_KEY, Settings.DEFAULT_COVER_WIDTH_PERCENT),
        Settings.DEFAULT_COVER_WIDTH_PERCENT,
        15,
        50
    )
end

function Settings.getDetailFontSize()
    return clampNumber(
        G_reader_settings:readSetting(DETAIL_FONT_SIZE_KEY, Settings.DEFAULT_DETAIL_FONT_SIZE),
        Settings.DEFAULT_DETAIL_FONT_SIZE,
        12,
        30
    )
end

function Settings.shouldApplyCover()
    return G_reader_settings:nilOrTrue(APPLY_COVER_KEY)
end

function Settings.flipApplyCover()
    G_reader_settings:flipNilOrTrue(APPLY_COVER_KEY)
end

function Settings.setCoverWidthPercent(value)
    G_reader_settings:saveSetting(COVER_WIDTH_PERCENT_KEY, value)
end

function Settings.setDetailFontSize(value)
    G_reader_settings:saveSetting(DETAIL_FONT_SIZE_KEY, value)
end

function Settings.deletePluginSettings()
    for key_index = 1, #SETTINGS_KEYS do
        G_reader_settings:delSetting(SETTINGS_KEYS[key_index])
    end
end

return Settings
