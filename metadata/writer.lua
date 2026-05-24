local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../i18n/po.lua")
local DocSettings = require("docsettings")
local dump = require("dump")
local InfoMessage = require("ui/widget/infomessage")
local logger = require("logger")
local MetadataMapper = require("metadata.mapper")
local UIManager = require("ui/uimanager")
local util = require("util")

local Writer = {}

local CUSTOM_METADATA_FILENAME = "custom_metadata.lua"

local function copyPropsWithoutDisplayTitle(props)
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

local function copySerializableOriginalProps(book_props)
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

local function flushCustomMetadataAtomic(custom_doc_settings, file)
    local sidecar_dirs = custom_doc_settings:getCustomLocationCandidates(file)
    local serialized = dump(custom_doc_settings.data, nil, true)

    for sidecar_index = 1, #sidecar_dirs do
        local sidecar_dir = sidecar_dirs[sidecar_index]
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

function Writer.getOriginalProps(file)
    local doc_settings = DocSettings:open(file)
    if doc_settings then
        return doc_settings:readSetting("doc_props")
    end
    return nil
end

local function mergeProps(base_props, custom_props)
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

local function selectUpdatedKey(updated_keys)
    local preferred_keys = { "title", "authors", "series", "keywords", "description", "identifiers" }
    for preferred_index = 1, #preferred_keys do
        local preferred_key = preferred_keys[preferred_index]
        for updated_index = 1, #updated_keys do
            if updated_keys[updated_index] == preferred_key then
                return updated_keys[updated_index]
            end
        end
    end
    return updated_keys[1]
end

local function broadcastMetadataChanged(file, updated_props, updated_keys)
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
    UIManager:broadcastEvent(Event:new("BookMetadataChanged", {
        filepath = file,
        doc_props = updated_props,
        metadata_key_updated = selectUpdatedKey(updated_keys),
        metadata_keys_updated = updated_keys,
    }))
end

function Writer.writeMetadata(meta, file, book_props)
    local original_props = copyPropsWithoutDisplayTitle(Writer.getOriginalProps(file))
        or copySerializableOriginalProps(book_props)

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
        return flushCustomMetadataAtomic(custom_doc_settings, file)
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

    local updated_props = mergeProps(book_props or original_props, persisted_custom_props)
    if book_props then
        for key, value in pairs(updated_props) do
            book_props[key] = value
        end
    end
    broadcastMetadataChanged(file, updated_props, updated_keys)
    return true
end

return Writer
