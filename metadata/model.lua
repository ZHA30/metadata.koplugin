local Model = {}

Model.STANDARD_FIELDS = {
    "title",
    "authors",
    "series",
    "series_index",
    "language",
    "keywords",
    "description",
    "identifiers",
    "rating",
    "publisher",
    "pubdate",
    "cover_urls",
    "display_sections",
    "provider_id",
    "provider_name",
}

Model.KOREADER_FIELDS = {
    "title",
    "authors",
    "series",
    "series_index",
    "language",
    "keywords",
    "description",
}

local function normalizeIdentifiers(meta)
    if meta.identifiers == nil then
        meta.identifiers = {}
    elseif type(meta.identifiers) ~= "table" then
        meta.identifiers = { raw = tostring(meta.identifiers) }
    end
    if meta.isbn and not meta.identifiers.isbn then
        meta.identifiers.isbn = meta.isbn
    end
end

function Model.searchResult(provider, result)
    result = result or {}
    result.provider_id = result.provider_id or provider.id
    result.provider_name = result.provider_name or provider.name
    return result
end

function Model.record(provider, meta)
    meta = meta or {}
    meta.keywords = meta.keywords or meta.tags
    normalizeIdentifiers(meta)
    meta.provider_id = meta.provider_id or provider.id
    meta.provider_name = meta.provider_name or provider.name
    return meta
end

return Model
