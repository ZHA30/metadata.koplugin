local AniList = require("metadata.providers.anilist")
local Bangumi = require("metadata.providers.bangumi")
local Douban = require("metadata.providers.douban")
local Google = require("metadata.providers.google")
local OpenLibrary = require("metadata.providers.openlibrary")

local Providers = {
    list = {
        Douban,
        Google,
        OpenLibrary,
        Bangumi,
        AniList,
    },
}

function Providers:getDefault()
    return self.list[1]
end

function Providers:getAll()
    return self.list
end

function Providers:getById(id)
    for _, provider in ipairs(self.list) do
        if provider.id == id then
            return provider
        end
    end
end

function Providers:getByIds(ids)
    if type(ids) ~= "table" then
        return self:getAll()
    end

    local selected = {}
    for _, id in ipairs(ids) do
        local provider = self:getById(id)
        if provider then
            table.insert(selected, provider)
        end
    end
    return selected
end

return Providers
