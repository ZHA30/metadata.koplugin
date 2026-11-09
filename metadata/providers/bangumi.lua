local _ = require("metadata.i18n")
local T = require("ffi/util").template
local JSON = require("json")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")

local Bangumi = {
    id = "bangumi",
    name = "Bangumi",
    cover_referer = "https://bangumi.tv/",
}

local API_URL = "https://api.bgm.tv/v0"
local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    .. "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/98.0.4758.102 Safari/537.36"

local function cleanText(text, multiline)
    if type(text) ~= "string" then
        return nil
    end
    if multiline then
        text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
        text = text:gsub("[ \t\f\v]+", " ")
        text = text:gsub(" *\n+ *", "\n")
        text = text:gsub("\n+", "\n")
    else
        text = text:gsub("%s+", " ")
    end
    text = text:match("^%s*(.-)%s*$")
    return #text > 0 and text or nil
end

local function encodeJson(value)
    local ok, data = pcall(JSON.encode, value)
    if ok and type(data) == "string" then
        return data
    end
end

local function decodeJson(body)
    local ok, data = pcall(JSON.decode, body or "")
    if ok and type(data) == "table" then
        return data
    end
    return nil, data
end

local function httpRequest(url, options)
    options = options or {}
    local sink = {}
    local headers = {
        ["User-Agent"] = USER_AGENT,
        ["Accept"] = "application/json",
        ["Accept-Encoding"] = "identity",
    }
    local source
    if options.body then
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#options.body)
        source = ltn12.source.string(options.body)
    end

    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local ok, code, response_headers, status = pcall(function()
        return socket.skip(1, http.request{
            url     = url,
            method  = options.method or "GET",
            headers = headers,
            source  = source,
            sink    = socketutil.table_sink(sink),
        })
    end)
    socketutil:reset_timeout()

    if not ok then
        return nil, tostring(code)
    end
    if tonumber(code) ~= 200 then
        return nil, "HTTP " .. tostring(status or code or response_headers or _("Request failed"))
    end
    return table.concat(sink)
end

local function bangumiSearch(query)
    local body = encodeJson({
        keyword = query,
        sort = "match",
        filter = {
            type = { 1 },
            nsfw = false,
        },
    })
    if not body then
        return nil, _("Failed to encode search request")
    end
    return httpRequest(API_URL .. "/search/subjects?limit=10", {
        method = "POST",
        body = body,
    })
end

local function bangumiDetail(id)
    return httpRequest(API_URL .. "/subjects/" .. socket_url.escape(tostring(id)))
end

local function infoboxValue(infobox, key)
    if type(infobox) ~= "table" then
        return nil
    end
    for _, item in ipairs(infobox) do
        if type(item) == "table" and item.key == key then
            return item.value
        end
    end
end

local function flattenValue(value)
    if type(value) == "string" or type(value) == "number" then
        return cleanText(tostring(value))
    end
    if type(value) ~= "table" then
        return nil
    end

    local parts = {}
    for _, item in ipairs(value) do
        if type(item) == "table" then
            local item_value = item.v or item.value
            if item_value then
                local label = item.k or item.key
                table.insert(parts, label and (label .. ": " .. tostring(item_value)) or tostring(item_value))
            end
        elseif item then
            table.insert(parts, tostring(item))
        end
    end
    return #parts > 0 and table.concat(parts, " / ") or nil
end

local function tagNames(subject)
    local tags = {}
    local source = type(subject) == "table" and subject.tags
    if type(source) == "table" then
        for _, tag in ipairs(source) do
            if type(tag) == "table" and tag.name then
                table.insert(tags, tag.name)
            end
        end
    end
    if #tags == 0 and type(subject.meta_tags) == "table" then
        for _, tag in ipairs(subject.meta_tags) do
            table.insert(tags, tostring(tag))
        end
    end
    return #tags > 0 and tags or nil
end

local function addCoverCandidates(meta, images)
    if type(images) ~= "table" then
        return
    end

    local candidates = {}
    local seen = {}
    local function add(url, label, source)
        if type(url) == "string" and url:match("^https?://") and not seen[url] then
            seen[url] = true
            table.insert(candidates, {
                url = url,
                label = label,
                source = source,
            })
        end
    end

    add(images.large, "Large cover", "bangumi_large")
    add(images.medium, "Medium cover", "bangumi_medium")
    add(images.common, "Common cover", "bangumi_common")
    add(images.small, "Small cover", "bangumi_small")
    add(images.grid, "Grid cover", "bangumi_grid")

    if #candidates > 0 then
        meta.cover_urls = candidates
        meta.cover_url = candidates[1].url
    end
end

local function addDisplayLine(lines, label, value)
    value = flattenValue(value)
    if value and #value > 0 then
        table.insert(lines, {
            label = label,
            value = value,
        })
    end
end

local function displaySections(subject)
    local lines = {}
    local info = subject.infobox

    local title = cleanText(subject.name_cn) or cleanText(subject.name)
    local chinese_title = flattenValue(infoboxValue(info, "中文名") or subject.name_cn)
    if chinese_title ~= title then
        addDisplayLine(lines, _("Chinese title"), chinese_title)
    end
    if subject.name ~= title then
        addDisplayLine(lines, _("Original title"), subject.name)
    end
    addDisplayLine(lines, _("Serialization"), infoboxValue(info, "连载杂志"))
    addDisplayLine(lines, _("Started"), infoboxValue(info, "开始"))
    if subject.rating and subject.rating.rank then
        table.insert(lines, T(_("Rank: %1"), subject.rating.rank))
    end

    if type(info) == "table" then
        for _, item in ipairs(info) do
            if type(item) == "table" and type(item.key) == "string" and item.key:match("^版本") then
                addDisplayLine(lines, item.key, item.value)
            end
        end
    end

    local sections = {}
    if #lines > 0 then
        table.insert(sections, { lines = lines })
    end
    return #sections > 0 and sections or nil
end

local function makeRecord(subject)
    local infobox = type(subject) == "table" and subject.infobox or nil
    local author = flattenValue(infoboxValue(infobox, "作者"))
    local meta = {
        title = cleanText(subject.name_cn) or cleanText(subject.name),
        authors = author and { author } or nil,
        publisher = flattenValue(infoboxValue(infobox, "出版社")),
        pubdate = cleanText(subject.date) or flattenValue(infoboxValue(infobox, "发售日")),
        description = cleanText(subject.summary, true),
        keywords = tagNames(subject),
        identifiers = {
            bangumi = subject.id and tostring(subject.id) or nil,
            isbn = flattenValue(infoboxValue(infobox, "ISBN")),
        },
        rating = subject.rating and tonumber(subject.rating.score),
        display_sections = displaySections(subject),
    }
    addCoverCandidates(meta, subject.images)
    return meta
end

function Bangumi.search(query)
    local body, err = bangumiSearch(query)
    if not body then
        return nil, err or _("Search request failed")
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, _("Failed to parse search results") .. ": " .. tostring(decode_err)
    end
    if type(data.data) ~= "table" or #data.data == 0 then
        return {}
    end

    local results = {}
    for _, subject in ipairs(data.data) do
        if type(subject) == "table" and subject.id then
            local meta = makeRecord(subject)
            if meta.title then
                table.insert(results, {
                    id = tostring(subject.id),
                    title = meta.title,
                    author = meta.authors and table.concat(meta.authors, ", ") or meta.publisher,
                    rating = meta.rating,
                    cover_url = meta.cover_url,
                })
            end
        end
    end

    return results
end

function Bangumi.fetchDetail(id)

    local body, err = bangumiDetail(id)
    if not body then
        return nil, err or _("Detail request failed")
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, _("Failed to parse book details") .. ": " .. tostring(decode_err)
    end
    return makeRecord(data)
end

return Bangumi
