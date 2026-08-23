local Mapper = {}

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
    local keys = { "isbn", "doi", "google", "douban", "openlibrary", "bangumi", "anilist" }
    for _, key in ipairs(keys) do
        if identifiers[key] and #tostring(identifiers[key]) > 0 then
            table.insert(parts, key .. ":" .. tostring(identifiers[key]))
        end
    end
    return #parts > 0 and table.concat(parts, "\n") or nil
end

function Mapper.toCustomProps(meta)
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
        table.insert(desc_parts, "Publisher: " .. meta.publisher)
    end
    if meta.pubdate then
        table.insert(desc_parts, "Published: " .. meta.pubdate)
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

return Mapper
