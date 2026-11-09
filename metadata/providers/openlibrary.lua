local _ = require("metadata.i18n")
local JSON = require("json")
local http = require("socket.http")
local socket = require("socket")
local socket_url = require("socket.url")
local socketutil = require("socketutil")
local util = require("util")

local OpenLibrary = {
    id = "openlibrary",
    name = "Open Library",
    cover_referer = "https://openlibrary.org/",
}

local SEARCH_URL = "https://openlibrary.org/search.json"
local BASE_URL = "https://openlibrary.org"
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
    local ok, data = pcall(JSON.decode, body or "", JSON.decode.simple)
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
        return nil, "HTTP " .. tostring(status or code or headers or _("Request failed"))
    end
    local data, err = decodeJson(table.concat(sink))
    if not data then return nil, _("Failed to parse response") .. ": " .. tostring(err) end
    return data
end

local function descriptionText(description)
    if type(description) == "table" then description = description.value end
    return cleanText(description, true)
end

local function coverUrl(book)
    for index = 1, #(book.covers or {}) do
        local id = book.covers[index]
        if id > 0 then return "https://covers.openlibrary.org/b/id/" .. id .. "-L.jpg?default=false" end
    end
end

function OpenLibrary.search(query)
    local data, err = httpGet(SEARCH_URL, {
        q = query,
        limit = 10,
        fields = "key,title,author_name,cover_i,cover_edition_key,edition_key",
    })
    if not data then return nil, err end
    if type(data.docs) ~= "table" then return nil, _("Invalid response") end
    local results = {}
    for index = 1, #data.docs do
        local doc = data.docs[index]
        local title = cleanText(doc.title)
        if doc.key and title then
            table.insert(results, {
                id = doc.key,
                title = title,
                author = doc.author_name and table.concat(doc.author_name, ", "),
                edition_id = doc.cover_edition_key or (doc.edition_key and doc.edition_key[1]),
                cover_url = doc.cover_i and "https://covers.openlibrary.org/b/id/" .. doc.cover_i .. "-L.jpg?default=false",
            })
        end
    end
    return results
end

function OpenLibrary.fetchDetail(id, search_result)
    local work_path = id:match("^/works/OL%d+W$") and id
        or (id:match("^OL%d+W$") and "/works/" .. id)
    if not work_path then return nil, _("Invalid Open Library ID") end
    local work, err = httpGet(BASE_URL .. work_path .. ".json")
    if not work then return nil, err end
    if not cleanText(work.title) then return nil, _("Book details not found") end

    -- Edition-specific fields must come from the same edition, not work-wide search aggregates.
    local edition_id = search_result and search_result.edition_id
    local book = work
    if edition_id then
        if not edition_id:match("^OL%d+M$") then return nil, _("Invalid Open Library ID") end
        book, err = httpGet(BASE_URL .. "/books/" .. edition_id .. ".json")
        if not book then return nil, err end
        local belongs_to_work = false
        for index = 1, #(book.works or {}) do
            if book.works[index].key == work_path then belongs_to_work = true; break end
        end
        if not belongs_to_work then return nil, _("Edition does not belong to this work") end
    end

    local authors = {}
    local author_refs = book.authors or work.authors or {}
    for index = 1, #author_refs do
        local ref = author_refs[index]
        local key = ref.key or (ref.author and ref.author.key)
        if key then
            local author
            author, err = httpGet(BASE_URL .. key .. ".json")
            if not author then return nil, err end
            local name = cleanText(author.name)
            if name then table.insert(authors, name) end
        end
    end
    local keywords = {}
    for index = 1, math.min(#(work.subjects or {}), 10) do
        local subject = cleanText(work.subjects[index])
        if subject then table.insert(keywords, subject) end
    end
    local identifiers = { openlibrary = id, openlibrary_edition = edition_id }
    if edition_id then
        local isbn13 = book.isbn_13 and book.isbn_13[1]
        local isbn10 = book.isbn_10 and book.isbn_10[1]
        identifiers.isbn = isbn13 or isbn10
        identifiers.isbn10 = isbn10
    end
    local title = cleanText(book.title)
    if not title then return nil, _("Book details not found") end
    local subtitle = cleanText(book.subtitle)
    if title and subtitle then title = title .. ": " .. subtitle end
    local meta = {
        title = title,
        authors = #authors > 0 and authors or nil,
        description = descriptionText(book.description) or descriptionText(work.description),
        keywords = #keywords > 0 and keywords or nil,
        identifiers = identifiers,
        cover_url = coverUrl(book),
    }
    if edition_id then
        meta.publisher = book.publishers and cleanText(table.concat(book.publishers, ", "))
        meta.pubdate = cleanText(book.publish_date)
        local language = book.languages and book.languages[1]
        meta.language = language and language.key:match("([^/]+)$")
        meta.series = book.series and cleanText(book.series[1])
        meta.cover_url = meta.cover_url or "https://covers.openlibrary.org/b/olid/" .. edition_id .. "-L.jpg?default=false"
    else
        meta.pubdate = cleanText(work.first_publish_date)
    end
    return meta
end

return OpenLibrary
