local JSON = require("json")
local http = require("socket.http")
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")
local util = require("util")
local Model = require("metadata.model")

local OpenLibrary = {
    id = "openlibrary",
    name = "Open Library",
    cover_referer = "https://openlibrary.org/",
}

local SEARCH_URL = "https://openlibrary.org/search.json"
local WORK_BASE_URL = "https://openlibrary.org"
local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    .. "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/98.0.4758.102 Safari/537.36"

local function cleanText(text, multiline)
    if type(text) ~= "string" then
        return nil
    end
    text = util.htmlToPlainTextIfHtml(text)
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

local function decodeJson(body)
    local ok, data = pcall(JSON.decode, body or "")
    if ok and type(data) == "table" then
        return data
    end
    return nil, data
end

local function httpGet(url, params)
    local full_url = url
    if params then
        local parts = {}
        for k, v in pairs(params) do
            table.insert(parts, socket_url.escape(k) .. "=" .. socket_url.escape(tostring(v)))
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

local function arrayOrNil(value)
    return type(value) == "table" and #value > 0 and value or nil
end

local function extractIsbn(isbn_list)
    if type(isbn_list) ~= "table" then
        return nil
    end
    -- Prefer ISBN-13 first, then ISBN-10
    for _, isbn in ipairs(isbn_list) do
        local clean = tostring(isbn):gsub("%s+", ""):gsub("-", "")
        if #clean == 13 then
            return clean
        end
    end
    for _, isbn in ipairs(isbn_list) do
        local clean = tostring(isbn):gsub("%s+", ""):gsub("-", "")
        if #clean == 10 then
            return clean
        end
    end
    if isbn_list[1] then
        return tostring(isbn_list[1]):gsub("%s+", "")
    end
    return nil
end

local function addCoverCandidates(meta, doc)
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

    if doc.cover_i and tonumber(doc.cover_i) and tonumber(doc.cover_i) > 0 then
        local cover_id = tostring(doc.cover_i)
        add("https://covers.openlibrary.org/b/id/" .. cover_id .. "-L.jpg?default=false", "Large cover", "openlibrary_id_large")
        add("https://covers.openlibrary.org/b/id/" .. cover_id .. "-M.jpg?default=false", "Medium cover", "openlibrary_id_medium")
        add("https://covers.openlibrary.org/b/id/" .. cover_id .. "-S.jpg?default=false", "Small cover", "openlibrary_id_small")
    end

    if type(doc.covers) == "table" then
        for _, cid in ipairs(doc.covers) do
            if tonumber(cid) and tonumber(cid) > 0 then
                local cover_id = tostring(cid)
                add("https://covers.openlibrary.org/b/id/" .. cover_id .. "-L.jpg?default=false", "Large cover", "openlibrary_id_large")
            end
        end
    end

    if doc.cover_edition_key and type(doc.cover_edition_key) == "string" then
        add("https://covers.openlibrary.org/b/olid/" .. doc.cover_edition_key .. "-L.jpg?default=false", "Edition cover", "openlibrary_edition_large")
    end

    local isbn = extractIsbn(doc.isbn)
    if isbn then
        add("https://covers.openlibrary.org/b/isbn/" .. isbn .. "-L.jpg?default=false", "ISBN cover", "openlibrary_isbn_large")
    end

    if #candidates > 0 then
        meta.cover_urls = candidates
        meta.cover_url = candidates[1].url
    end
end

local function makeRecordFromDoc(doc)
    doc = type(doc) == "table" and doc or {}

    local title = cleanText(doc.title)
    if title and doc.subtitle and #doc.subtitle > 0 then
        title = title .. ": " .. cleanText(doc.subtitle)
    end

    local pubdate
    if doc.first_publish_year then
        pubdate = tostring(doc.first_publish_year)
    elseif type(doc.publish_date) == "table" and doc.publish_date[1] then
        pubdate = cleanText(doc.publish_date[1])
    end

    local publisher
    if type(doc.publisher) == "table" and #doc.publisher > 0 then
        publisher = cleanText(table.concat(doc.publisher, ", "))
    elseif type(doc.publisher) == "string" then
        publisher = cleanText(doc.publisher)
    end

    local series
    local series_index
    if type(doc.series_name) == "table" and doc.series_name[1] then
        series = cleanText(doc.series_name[1])
    elseif type(doc.series) == "table" and doc.series[1] then
        series = cleanText(doc.series[1])
    end
    if type(doc.series_position) == "table" and doc.series_position[1] then
        series_index = cleanText(tostring(doc.series_position[1]))
    end

    local isbn = extractIsbn(doc.isbn)
    local work_key = doc.key and doc.key:match("([^/]+)$") or doc.key

    local rating
    if doc.ratings_average and tonumber(doc.ratings_average) then
        local avg = tonumber(doc.ratings_average) * 2
        rating = math.floor(avg * 10 + 0.5) / 10
    end

    local language
    if type(doc.language) == "table" and doc.language[1] then
        language = cleanText(doc.language[1])
    end

    local keywords
    if type(doc.subject) == "table" and #doc.subject > 0 then
        keywords = {}
        for i = 1, math.min(#doc.subject, 10) do
            local kw = cleanText(doc.subject[i])
            if kw then
                table.insert(keywords, kw)
            end
        end
        if #keywords == 0 then
            keywords = nil
        end
    end

    local meta = {
        title = title,
        authors = arrayOrNil(doc.author_name),
        publisher = publisher,
        pubdate = pubdate,
        series = series,
        series_index = series_index,
        language = language,
        keywords = keywords,
        rating = rating,
        identifiers = {
            openlibrary = work_key,
            isbn = isbn,
        },
    }

    addCoverCandidates(meta, doc)
    return meta
end

local function extractDescription(work_data)
    if not work_data then
        return nil
    end
    local desc = work_data.description
    if type(desc) == "string" then
        return cleanText(desc, true)
    elseif type(desc) == "table" and desc.value then
        return cleanText(desc.value, true)
    end
    return nil
end

function OpenLibrary.search(query)
    local params = {
        q = query,
        limit = 10,
    }

    local body, err = httpGet(SEARCH_URL, params)
    if not body then
        return nil, err or "Search request failed"
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, "Failed to parse search results: " .. tostring(decode_err)
    end
    if type(data.docs) ~= "table" or #data.docs == 0 then
        return nil, "No search results found"
    end

    local results = {}
    for _, doc in ipairs(data.docs) do
        if type(doc) == "table" and doc.key then
            local meta = makeRecordFromDoc(doc)
            if meta.title then
                table.insert(results, Model.searchResult(OpenLibrary, {
                    id = doc.key,
                    title = meta.title,
                    author = meta.authors and table.concat(meta.authors, ", ") or meta.publisher,
                    rating = meta.rating,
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

function OpenLibrary.fetchDetail(id, search_result)
    local meta = search_result and search_result.meta or {}

    local work_path = tostring(id)
    if not work_path:match("^/") then
        work_path = "/works/" .. work_path
    end

    local body, _ = httpGet(WORK_BASE_URL .. work_path .. ".json")
    if body then
        local work_data = decodeJson(body)
        if work_data then
            local desc = extractDescription(work_data)
            if desc then
                meta.description = desc
            end

            if work_data.title and not meta.title then
                meta.title = cleanText(work_data.title)
            end

            if type(work_data.covers) == "table" and #work_data.covers > 0 then
                addCoverCandidates(meta, { covers = work_data.covers })
            end

            if not meta.keywords and type(work_data.subjects) == "table" then
                local keywords = {}
                for i = 1, math.min(#work_data.subjects, 10) do
                    local kw = cleanText(work_data.subjects[i])
                    if kw then
                        table.insert(keywords, kw)
                    end
                end
                if #keywords > 0 then
                    meta.keywords = keywords
                end
            end
        end
    end

    return Model.record(OpenLibrary, meta)
end

return OpenLibrary
