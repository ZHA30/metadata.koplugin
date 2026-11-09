local _ = require("metadata.i18n")
local DocSettings = require("docsettings")
local dump = require("dump")
local logger = require("logger")
local UIManager = require("ui/uimanager")
local util = require("util")
local ffiutil = require("ffi/util")

local Writer = {}

local function joinLines(value)
    if type(value) == "table" then
        return table.concat(value, "\n")
    end
    return value
end

local function identifierText(identifiers)
    if type(identifiers) ~= "table" then
        return identifiers
    end

    local parts = {}
    local keys = { "isbn", "isbn10", "doi", "google", "douban", "bangumi", "cn",
        "openlibrary", "openlibrary_edition", "anilist" }
    for _, key in ipairs(keys) do
        if identifiers[key] and #tostring(identifiers[key]) > 0 then
            table.insert(parts, key .. ":" .. tostring(identifiers[key]))
        end
    end
    return #parts > 0 and table.concat(parts, "\n") or nil
end

local function toCustomProps(meta)
    local props = {}
    local updated_keys = {}
    local function set(key, value)
        if value ~= nil and value ~= "" then
            props[key] = value
            table.insert(updated_keys, key)
        end
    end

    set("title", meta.title)
    set("authors", joinLines(meta.authors))
    set("series", meta.series)
    set("series_index", meta.series_index)
    set("language", meta.language)
    set("keywords", joinLines(meta.keywords))

    local desc_parts = {}
    if meta.publisher then
        table.insert(desc_parts, _("Publisher") .. ": " .. meta.publisher)
    end
    if meta.pubdate then
        table.insert(desc_parts, _("Published") .. ": " .. meta.pubdate)
    end
    if meta.identifiers and meta.identifiers.isbn then
        table.insert(desc_parts, "ISBN: " .. meta.identifiers.isbn)
    end
    if meta.description and #meta.description > 0 then
        table.insert(desc_parts, meta.description)
    end
    if #desc_parts > 0 then
        set("description", table.concat(desc_parts, "\n\n"))
    end

    set("identifiers", identifierText(meta.identifiers))
    return props, updated_keys
end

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

    local new_custom_props, updated_keys = toCustomProps(meta)

    if next(new_custom_props) == nil then
        return false, _("No metadata to apply")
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
    custom_doc_settings:saveSetting("custom_props", custom_props)
    if custom_metadata_file == nil and original_props then
        custom_doc_settings:saveSetting("doc_props", original_props)
    end
    local written_custom_metadata_file = flushCustomMetadataAtomic(custom_doc_settings, file)
    if not written_custom_metadata_file then
        logger.warn("Metadata: metadata apply failed", file)
        return false, _("Metadata apply failed")
    end

    local updated_props = mergeProps(book_props or original_props, custom_props)
    if book_props then
        for key, value in pairs(updated_props) do
            book_props[key] = value
        end
    end
    broadcastMetadataChanged(file, updated_props, updated_keys)
    return true
end

function Writer.writeCover(file, image_file)
    local old_cover = DocSettings:findCustomCoverFile(file)
    local filename = "/cover." .. util.getFileNameSuffix(image_file):lower()
    for _, sidecar_dir in ipairs(DocSettings:getCustomLocationCandidates(file)) do
        util.makePath(sidecar_dir)
        local target = sidecar_dir .. filename
        local temp_target = target .. ".tmp"
        if ffiutil.copyFile(image_file, temp_target) == nil then
            if os.rename(temp_target, target) then
                if old_cover and old_cover ~= target then
                    os.remove(old_cover)
                end
                return true
            end
        end
        os.remove(temp_target)
    end
end

return Writer
