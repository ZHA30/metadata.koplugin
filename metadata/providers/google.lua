local JSON = require("json")
local http = require("socket.http")
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")
local util = require("util")
local Model = require("metadata.model")

local Google = {
    id = "google",
    name = "Google Books",
    cover_referer = "https://books.google.com/",
}

local API_URL = "https://www.googleapis.com/books/v1/volumes"
local API_KEY_SETTINGS_KEY = "metadata_google_api_key"
local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    .. "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/98.0.4758.102 Safari/537.36"

local function cleanText(text)
    if type(text) ~= "string" then
        return nil
    end
    text = util.htmlToPlainTextIfHtml(text)
    text = text:gsub("%s+", " "):match("^%s*(.-)%s*$")
    return #text > 0 and text or nil
end

local function httpsImageUrl(url)
    if type(url) ~= "string" then
        return nil
    end
    return (url:gsub("^http://", "https://"))
end

local function httpGet(url, params)
    local full_url = url
    if params then
        local parts = {}
        for k, v in pairs(params) do
            table.insert(parts, socket_url.escape(k) .. "=" .. socket_url.escape(v))
        end
        full_url = url .. "?" .. table.concat(parts, "&")
    end

    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local sink = {}
    local ok, code, headers, status = pcall(function()
        return socket.skip(1, http.request{
            url     = full_url,
            method  = "GET",
            headers = {
                ["User-Agent"] = USER_AGENT,
                ["Accept"] = "application/json",
                ["Accept-Encoding"] = "identity",
            },
            sink    = socketutil.table_sink(sink),
        })
    end)
    socketutil:reset_timeout()

    if not ok then
        return nil, tostring(code)
    end
    if tonumber(code) ~= 200 then
        return nil, "HTTP " .. tostring(status or code or headers or "request failed")
    end
    return table.concat(sink)
end

function Google.getApiKey(_self)
    local api_key = G_reader_settings:readSetting(API_KEY_SETTINGS_KEY)
    if type(api_key) ~= "string" then
        return nil
    end
    api_key = api_key:match("^%s*(.-)%s*$")
    return #api_key > 0 and api_key or nil
end

function Google.setApiKey(_self, api_key)
    if type(api_key) ~= "string" then
        G_reader_settings:delSetting(API_KEY_SETTINGS_KEY)
        return
    end
    api_key = api_key:match("^%s*(.-)%s*$")
    if #api_key == 0 then
        G_reader_settings:delSetting(API_KEY_SETTINGS_KEY)
        return
    end
    G_reader_settings:saveSetting(API_KEY_SETTINGS_KEY, api_key)
end

function Google:hasApiKey()
    return self:getApiKey() ~= nil
end

local function decodeJson(body)
    local ok, data = pcall(JSON.decode, body or "")
    if ok and type(data) == "table" then
        return data
    end
    return nil, data
end

local function arrayOrNil(value)
    return type(value) == "table" and #value > 0 and value or nil
end

local function addCoverCandidates(meta, image_links)
    if type(image_links) ~= "table" then
        return
    end

    local candidates = {}
    local seen = {}
    local function add(url, label, source)
        url = httpsImageUrl(url)
        if url and not seen[url] then
            seen[url] = true
            table.insert(candidates, {
                url = url,
                label = label,
                source = source,
            })
        end
    end

    add(image_links.extraLarge, "Extra large cover", "google_extra_large")
    add(image_links.large, "Large cover", "google_large")
    add(image_links.medium, "Medium cover", "google_medium")
    add(image_links.small, "Small cover", "google_small")
    add(image_links.thumbnail, "Thumbnail cover", "google_thumbnail")
    add(image_links.smallThumbnail, "Small thumbnail cover", "google_small_thumbnail")

    if #candidates > 0 then
        meta.cover_urls = candidates
        meta.cover_url = candidates[1].url
    end
end

local function extractIdentifiers(info)
    local identifiers = {}
    local source = type(info) == "table" and info.industryIdentifiers
    if type(source) == "table" then
        for _, item in ipairs(source) do
            if type(item) == "table" and item.identifier then
                local value = tostring(item.identifier):gsub("%s+", "")
                if item.type == "ISBN_13" then
                    identifiers.isbn = identifiers.isbn or value
                elseif item.type == "ISBN_10" then
                    identifiers.isbn10 = identifiers.isbn10 or value
                    identifiers.isbn = identifiers.isbn or value
                elseif item.type then
                    identifiers[item.type:lower()] = value
                end
            end
        end
    end
    return next(identifiers) and identifiers or nil
end

local function makeRecord(item)
    local info = type(item) == "table" and item.volumeInfo or {}
    local meta = {
        title = cleanText(info.title),
        authors = arrayOrNil(info.authors),
        publisher = cleanText(info.publisher),
        pubdate = cleanText(info.publishedDate),
        description = cleanText(info.description),
        language = cleanText(info.language),
        keywords = arrayOrNil(info.categories),
        identifiers = extractIdentifiers(info),
    }
    addCoverCandidates(meta, info.imageLinks)
    return meta
end

function Google.search(query)
    local params = {
        q = query,
        maxResults = 10,
        printType = "books",
    }
    local api_key = Google:getApiKey()
    if api_key then
        params.key = api_key
    end

    local body, err = httpGet(API_URL, params)
    if not body then
        return nil, err or "Search request failed"
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, "Failed to parse search results: " .. tostring(decode_err)
    end
    if type(data.items) ~= "table" or #data.items == 0 then
        return nil, "No search results found"
    end

    local results = {}
    for _, item in ipairs(data.items) do
        if type(item) == "table" and item.id then
            local meta = makeRecord(item)
            if meta.title then
                table.insert(results, Model.searchResult(Google, {
                    id = item.id,
                    title = meta.title,
                    author = meta.authors and table.concat(meta.authors, ", ") or meta.publisher,
                    cover_url = meta.cover_url,
                    meta = meta,
                }))
            end
        end
    end

    if #results == 0 then
        return nil, "No search results found"
    end
    return results
end

function Google.fetchDetail(id, search_result)
    if search_result and search_result.meta then
        return Model.record(Google, search_result.meta)
    end

    local params
    local api_key = Google:getApiKey()
    if api_key then
        params = { key = api_key }
    end

    local body, err = httpGet(API_URL .. "/" .. socket_url.escape(id), params)
    if not body then
        return nil, err or "Detail request failed"
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, "Failed to parse book details: " .. tostring(decode_err)
    end
    return Model.record(Google, makeRecord(data))
end

return Google
