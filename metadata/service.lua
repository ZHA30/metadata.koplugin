local Cover = require("metadata.cover")
local Registry = require("metadata.registry")

local Service = {}

local function protectedCall(func, ...)
    local args = { ... }
    local ok, result, err = pcall(function()
        return func(unpack(args))
    end)
    if not ok then
        return nil, tostring(result)
    end
    return result, err
end

function Service.getDefaultProvider(_self)
    return Registry:getDefault()
end

function Service:getProviderForRecord(record)
    return Registry:getById(type(record) == "table" and record.provider_id) or self:getDefaultProvider()
end

function Service.search(_self, query, provider_ids)
    local results = {}
    local errors = {}

    for _, provider in ipairs(Registry:getByIds(provider_ids)) do
        local provider_results, err = protectedCall(provider.search, query)
        if provider_results then
            for _, result in ipairs(provider_results) do
                table.insert(results, result)
            end
        elseif err then
            table.insert(errors, provider.name .. ": " .. err)
        end
    end

    if #results > 0 then
        return results
    end
    if #errors > 0 then
        return nil, table.concat(errors, "\n")
    end
    return nil, "No search results found"
end

function Service:fetchDetail(result)
    local provider = self:getProviderForRecord(result)
    local id = type(result) == "table" and result.id or result
    return protectedCall(provider.fetchDetail, id, type(result) == "table" and result or nil)
end

function Service:downloadCover(meta, index)
    local candidate = Cover.candidates(meta)[1]
    if not candidate then
        return nil
    end
    local provider = self:getProviderForRecord(meta)
    local tmp_path = Cover.tempPath(candidate.url, index or 1)
    local code, err = Cover.download(candidate.url, tmp_path, provider.cover_referer)
    if code ~= 200 then
        os.remove(tmp_path)
        return nil, err or code
    end
    return tmp_path
end

return Service
