local _ = require("metadata.i18n")
local http = require("socket.http")
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")

local Bangumi = require("metadata.providers.bangumi")
local Douban = require("metadata.providers.douban")
local Google = require("metadata.providers.google")
local OpenLibrary = require("metadata.providers.openlibrary")
local AniList = require("metadata.providers.anilist")

local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    .. "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/98.0.4758.102 Safari/537.36"

local Providers = {
    list = {
        Douban,
        Google,
        OpenLibrary,
        Bangumi,
        AniList,
    },
}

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


local function closeFile(file)
    if file then
        pcall(function()
            file:close()
        end)
    end
end

local function fileSuffix(url)
    local ok, parsed = pcall(socket_url.parse, url or "")
    local path = ok and parsed and parsed.path or ""
    local suffix = path:match("%.([%w]+)$")
    suffix = suffix and suffix:lower()
    if suffix == "jpeg" then
        return "jpg"
    end
    if suffix == "jpg" or suffix == "png" or suffix == "webp" or suffix == "gif" then
        return suffix
    end
    return "jpg"
end

function Providers.coverCandidates(meta)
    local candidates = {}
    local seen = {}
    local function add(candidate)
        local url = type(candidate) == "table" and candidate.url or candidate
        if type(url) ~= "string" or not url:match("^https?://") or seen[url] then
            return
        end
        seen[url] = true
        if type(candidate) == "table" then
            table.insert(candidates, candidate)
        else
            table.insert(candidates, { url = url })
        end
    end

    if meta.cover_urls then
        for _, candidate in ipairs(meta.cover_urls) do
            add(candidate)
        end
    end
    add(meta.cover_url)
    return candidates
end

function Providers.coverTempPath(url, index)
    local path = os.tmpname()
    os.remove(path) -- os.tmpname() may create the base file.
    return string.format("%s.metadata-cover-%d.%s", path, index, fileSuffix(url))
end

local function downloadCoverFile(url, tmp_path, referer)
    local current_url = url

    for redirect_index = 1, 5 do
        local tmp_file = io.open(tmp_path, "wb")
        if not tmp_file then
            return nil, _("cannot create temporary file")
        end

        socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
        local ok, code, headers, status = pcall(function()
            return socket.skip(1, http.request{
                url     = current_url,
                method  = "GET",
                headers = {
                    ["User-Agent"] = USER_AGENT,
                    ["Accept"] = "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8",
                    ["Accept-Encoding"] = "identity",
                    ["Referer"] = referer,
                },
                sink    = socketutil.file_sink(tmp_file),
            })
        end)
        socketutil:reset_timeout()

        if not ok then
            closeFile(tmp_file)
            return nil, tostring(code)
        end

        closeFile(tmp_file)
        code = tonumber(code)
        if code == 200 then
            return code
        end

        os.remove(tmp_path)
        local is_redirect = code == 301 or code == 302 or code == 303 or code == 307 or code == 308
        if headers and headers.location and is_redirect then
            if redirect_index == 5 then
                return nil, _("too many redirects")
            end
            local next_url = socket_url.absolute(current_url, headers.location)
            if current_url:match("^https://") and next_url:match("^http://") then
                return code, _("insecure HTTPS to HTTP redirect")
            end
            current_url = next_url
        else
            return code, status
        end
    end
end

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

function Providers:search(query, provider_ids)
    local results = {}
    local errors = {}

    for _, provider in ipairs(self:getByIds(provider_ids)) do
        local provider_results, err = protectedCall(provider.search, query)
        if provider_results then
            for _, result in ipairs(provider_results) do
                result.provider_id = provider.id
                result.provider_name = provider.name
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
    return results
end

function Providers:fetchDetail(result)
    local provider = self:getById(result.provider_id)
    local meta, err = protectedCall(provider.fetchDetail, result.id, result)
    if meta then
        meta.provider_id = provider.id
        meta.provider_name = provider.name
    end
    return meta, err
end

function Providers:downloadCover(meta, index, tmp_path)
    local candidate = self.coverCandidates(meta)[1]
    if not candidate then
        return nil
    end
    local provider = self:getById(meta.provider_id)
    tmp_path = tmp_path or self.coverTempPath(candidate.url, index or 1)
    local code, err = downloadCoverFile(candidate.url, tmp_path, provider.cover_referer)
    if code ~= 200 then
        os.remove(tmp_path)
        return nil, err or code
    end
    return tmp_path
end

return Providers
