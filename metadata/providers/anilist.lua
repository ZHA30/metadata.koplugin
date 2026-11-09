local _ = require("metadata.i18n")
local JSON = require("json")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")

local AniList = {
    id = "anilist",
    name = "AniList",
    cover_referer = "https://anilist.co/",
}

local API_URL = "https://graphql.anilist.co"
local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    .. "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/98.0.4758.102 Safari/537.36"

local SEARCH_QUERY = [[
query ($search: String) {
  Page(page: 1, perPage: 10) {
    media(search: $search, type: MANGA, sort: SEARCH_MATCH) {
      id
      title { userPreferred english romaji native }
      averageScore
      coverImage { extraLarge large medium }
      staff(sort: RELEVANCE, perPage: 8) {
        edges { role node { name { full native userPreferred } } }
      }
    }
  }
}
]]

local DETAIL_QUERY = [[
query ($id: Int, $staffPage: Int) {
  Media(id: $id, type: MANGA) {
    id
    title { userPreferred english romaji native }
    description
    coverImage { extraLarge large medium }
    format
    status
    chapters
    volumes
    genres
    tags { name isMediaSpoiler isGeneralSpoiler }
    averageScore
    startDate { year month day }
    staff(sort: RELEVANCE, page: $staffPage, perPage: 50) {
      edges { role node { name { full native userPreferred } } }
      pageInfo { hasNextPage }
    }
  }
}
]]

local function cleanText(text)
    if type(text) ~= "string" then return nil end
    text = util.htmlToPlainTextIfHtml(text)
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("[ \t\f\v]+", " "):gsub(" *\n+ *", "\n")
    text = text:match("^%s*(.-)%s*$")
    return #text > 0 and text or nil
end

local function request(query, variables)
    local body = JSON.encode({ query = query, variables = variables })
    local sink = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local ok, code, headers, status = pcall(function()
        return socket.skip(1, http.request{
            url = API_URL,
            method = "POST",
            headers = {
                ["User-Agent"] = USER_AGENT,
                ["Accept"] = "application/json",
                ["Accept-Encoding"] = "identity",
                ["Content-Type"] = "application/json",
                ["Content-Length"] = tostring(#body),
            },
            source = ltn12.source.string(body),
            sink = socketutil.table_sink(sink),
        })
    end)
    socketutil:reset_timeout()
    if not ok then return nil, tostring(code) end
    if tonumber(code) ~= 200 then
        return nil, "HTTP " .. tostring(status or code or headers or _("Request failed"))
    end
    local decoded, data = pcall(JSON.decode, table.concat(sink), JSON.decode.simple)
    if not decoded or type(data) ~= "table" then
        return nil, _("Failed to parse response")
    end
    if data.errors and #data.errors > 0 then
        local errors = {}
        for index = 1, #data.errors do
            errors[index] = data.errors[index].message
        end
        return nil, table.concat(errors, "\n")
    end
    if type(data.data) ~= "table" then return nil, _("Invalid response") end
    return data.data
end

local author_roles = {
    ["story & art"] = true,
    ["story"] = true,
    ["art"] = true,
    ["original creator"] = true,
    ["original story"] = true,
    ["author"] = true,
    ["writer"] = true,
    ["illustrator"] = true,
    ["illustration"] = true,
}

local function extractAuthors(staff)
    local authors, seen = {}, {}
    for index = 1, #(staff and staff.edges or {}) do
        local edge = staff.edges[index]
        local role = edge.role:lower():match("^%s*(.-)%s*$")
        if author_roles[role] then
            local names = edge.node.name
            local name = cleanText(names.userPreferred) or cleanText(names.full) or cleanText(names.native)
            if name and not seen[name] then
                seen[name] = true
                table.insert(authors, name)
            end
        end
    end
    return #authors > 0 and authors or nil
end

local function formatDate(date)
    if not date or not date.year then return nil end
    local text = string.format("%04d", date.year)
    if date.month then
        text = text .. string.format("-%02d", date.month)
        if date.day then text = text .. string.format("-%02d", date.day) end
    end
    return text
end

local function makeRecord(media)
    local title = media.title or {}
    local meta = {
        title = cleanText(title.userPreferred) or cleanText(title.english)
            or cleanText(title.romaji) or cleanText(title.native),
        authors = extractAuthors(media.staff),
        pubdate = formatDate(media.startDate),
        description = cleanText(media.description),
        rating = media.averageScore and media.averageScore / 10,
        identifiers = { anilist = tostring(media.id) },
    }
    local keywords, seen = {}, {}
    local function addKeyword(value)
        local text = cleanText(value)
        if text and not seen[text] and #keywords < 12 then
            seen[text] = true
            table.insert(keywords, text)
        end
    end
    for index = 1, #(media.genres or {}) do addKeyword(media.genres[index]) end
    for index = 1, #(media.tags or {}) do
        local tag = media.tags[index]
        if not tag.isMediaSpoiler and not tag.isGeneralSpoiler then addKeyword(tag.name) end
    end
    meta.keywords = #keywords > 0 and keywords or nil
    local image = media.coverImage
    meta.cover_url = image and (image.extraLarge or image.large or image.medium)

    local lines = {}
    local function addLine(label, value)
        if value ~= nil then table.insert(lines, { label = label, value = tostring(value) }) end
    end
    addLine(_("English title"), cleanText(title.english))
    addLine(_("Romaji title"), cleanText(title.romaji))
    addLine(_("Native title"), cleanText(title.native))
    local formats = { MANGA = _("Manga"), NOVEL = _("Light novel"), ONE_SHOT = _("One-shot") }
    local statuses = {
        FINISHED = _("Finished"), RELEASING = _("Releasing"),
        NOT_YET_RELEASED = _("Not yet released"), CANCELLED = _("Cancelled"), HIATUS = _("Hiatus"),
    }
    addLine(_("Format"), formats[media.format] or media.format)
    addLine(_("Status"), statuses[media.status] or media.status)
    addLine(_("Volumes"), media.volumes)
    addLine(_("Chapters"), media.chapters)
    if #lines > 0 then meta.display_sections = {{ lines = lines }} end
    return meta
end

function AniList.search(query)
    local data, err = request(SEARCH_QUERY, { search = query })
    if not data then return nil, err end
    if not data.Page or type(data.Page.media) ~= "table" then return nil, _("Invalid response") end
    local results = {}
    for index = 1, #data.Page.media do
        local media = data.Page.media[index]
        local meta = makeRecord(media)
        if meta.title then
            table.insert(results, {
                id = tostring(media.id),
                title = meta.title,
                author = meta.authors and table.concat(meta.authors, ", "),
                rating = meta.rating,
                cover_url = meta.cover_url,
            })
        end
    end
    return results
end

function AniList.fetchDetail(id)
    local media_id = tonumber(id)
    if not media_id then return nil, _("Invalid AniList ID") end
    local page, media = 1
    while true do
        local data, err = request(DETAIL_QUERY, { id = media_id, staffPage = page })
        if not data then return nil, err end
        local current = data.Media
        if type(current) ~= "table" or not current.id then return nil, _("Book details not found") end
        if not media then
            media = current
        else
            for index = 1, #current.staff.edges do
                table.insert(media.staff.edges, current.staff.edges[index])
            end
        end
        if not current.staff.pageInfo.hasNextPage then break end
        page = page + 1
    end
    return makeRecord(media)
end

return AniList
