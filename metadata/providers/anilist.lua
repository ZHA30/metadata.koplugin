local JSON = require("json")
local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local util = require("util")
local Model = require("metadata.model")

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
      title {
        romaji
        english
        native
        userPreferred
      }
      description
      coverImage {
        extraLarge
        large
        medium
      }
      bannerImage
      format
      status
      chapters
      volumes
      genres
      tags {
        name
        rank
        isMediaSpoiler
      }
      averageScore
      startDate {
        year
        month
        day
      }
      staff(sort: RELEVANCE, perPage: 8) {
        edges {
          role
          node {
            name {
              full
              native
              userPreferred
            }
          }
        }
      }
      siteUrl
      countryOfOrigin
    }
  }
}
]]

local DETAIL_QUERY = [[
query ($id: Int) {
  Media(id: $id, type: MANGA) {
    id
    title {
      romaji
      english
      native
      userPreferred
    }
    description
    coverImage {
      extraLarge
      large
      medium
    }
    bannerImage
    format
    status
    chapters
    volumes
    genres
    tags {
      name
      rank
      isMediaSpoiler
    }
    averageScore
    startDate {
      year
      month
      day
    }
    staff(sort: RELEVANCE, perPage: 12) {
      edges {
        role
        node {
          name {
            full
            native
            userPreferred
          }
        }
      }
    }
    siteUrl
    countryOfOrigin
  }
}
]]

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

local function httpRequest(url, body)
    local sink = {}
    local headers = {
        ["User-Agent"] = USER_AGENT,
        ["Accept"] = "application/json",
        ["Accept-Encoding"] = "identity",
        ["Content-Type"] = "application/json",
        ["Content-Length"] = tostring(#body),
    }

    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local ok, code, response_headers, status = pcall(function()
        return socket.skip(1, http.request{
            url     = url,
            method  = "POST",
            headers = headers,
            source  = ltn12.source.string(body),
            sink    = socketutil.table_sink(sink),
        })
    end)
    socketutil:reset_timeout()

    if not ok then
        return nil, tostring(code)
    end
    if tonumber(code) ~= 200 then
        return nil, "HTTP " .. tostring(status or code or response_headers or "request failed")
    end
    return table.concat(sink)
end

local function extractPrimaryTitle(title_obj)
    if type(title_obj) ~= "table" then
        return nil
    end
    return cleanText(title_obj.userPreferred)
        or cleanText(title_obj.english)
        or cleanText(title_obj.romaji)
        or cleanText(title_obj.native)
end

local function extractAuthors(staff)
    if type(staff) ~= "table" or type(staff.edges) ~= "table" then
        return nil
    end

    local authors = {}
    local seen = {}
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
        ["character design"] = true,
    }

    for _, edge in ipairs(staff.edges) do
        if type(edge) == "table" and type(edge.node) == "table" and edge.node.name then
            local role = edge.role and edge.role:lower() or ""
            local name = edge.node.name.userPreferred or edge.node.name.full or edge.node.name.native
            if name and not seen[name] then
                for pattern, _ in pairs(author_roles) do
                    if role:find(pattern, 1, true) then
                        seen[name] = true
                        table.insert(authors, name)
                        break
                    end
                end
            end
        end
    end

    if #authors == 0 then
        for _, edge in ipairs(staff.edges) do
            if type(edge) == "table" and type(edge.node) == "table" and edge.node.name then
                local name = edge.node.name.userPreferred or edge.node.name.full or edge.node.name.native
                if name and not seen[name] then
                    seen[name] = true
                    table.insert(authors, name)
                    if #authors >= 2 then
                        break
                    end
                end
            end
        end
    end

    return #authors > 0 and authors or nil
end

local function extractKeywords(genres, tags)
    local keywords = {}
    local seen = {}

    if type(genres) == "table" then
        for _, genre in ipairs(genres) do
            local clean = cleanText(genre)
            if clean and not seen[clean] then
                seen[clean] = true
                table.insert(keywords, clean)
            end
        end
    end

    if type(tags) == "table" then
        for _, tag in ipairs(tags) do
            if type(tag) == "table" and not tag.isMediaSpoiler and tag.name then
                local clean = cleanText(tag.name)
                if clean and not seen[clean] then
                    seen[clean] = true
                    table.insert(keywords, clean)
                    if #keywords >= 12 then
                        break
                    end
                end
            end
        end
    end

    return #keywords > 0 and keywords or nil
end

local function addCoverCandidates(meta, media)
    if type(media) ~= "table" then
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

    if type(media.coverImage) == "table" then
        add(media.coverImage.extraLarge, "Extra large cover", "anilist_extra_large")
        add(media.coverImage.large, "Large cover", "anilist_large")
        add(media.coverImage.medium, "Medium cover", "anilist_medium")
    end
    add(media.bannerImage, "Banner image", "anilist_banner")

    if #candidates > 0 then
        meta.cover_urls = candidates
        meta.cover_url = candidates[1].url
    end
end

local function formatStartDate(startDate)
    if type(startDate) ~= "table" or not startDate.year then
        return nil
    end
    local year = tonumber(startDate.year)
    local month = tonumber(startDate.month) or 1
    local day = tonumber(startDate.day) or 1
    return string.format("%04d-%02d-%02d", year, month, day)
end

local function formatScore(score)
    if not score or not tonumber(score) then
        return nil
    end
    return math.floor((tonumber(score) / 10) * 10 + 0.5) / 10
end

local function formatFormat(fmt)
    local map = {
        MANGA = "Manga",
        NOVEL = "Light Novel",
        ONE_SHOT = "One Shot",
    }
    return map[fmt] or fmt
end

local function formatStatus(status)
    local map = {
        FINISHED = "Finished",
        RELEASING = "Releasing",
        NOT_YET_RELEASED = "Not Yet Released",
        CANCELLED = "Cancelled",
        HIATUS = "Hiatus",
    }
    return map[status] or status
end

local function addDisplayLine(lines, label, value)
    if value and #tostring(value) > 0 then
        table.insert(lines, {
            label = label,
            value = tostring(value),
        })
    end
end

local function displaySections(media, meta)
    local lines = {}
    local title = media.title or {}

    addDisplayLine(lines, "English Title", cleanText(title.english))
    addDisplayLine(lines, "Romaji Title", cleanText(title.romaji))
    addDisplayLine(lines, "Native Title", cleanText(title.native))
    addDisplayLine(lines, "Format", formatFormat(media.format))
    addDisplayLine(lines, "Status", formatStatus(media.status))

    if media.volumes then
        addDisplayLine(lines, "Volumes", tostring(media.volumes))
    end
    if media.chapters then
        addDisplayLine(lines, "Chapters", tostring(media.chapters))
    end
    if meta.pubdate then
        addDisplayLine(lines, "Start Date", meta.pubdate)
    end
    if meta.rating then
        addDisplayLine(lines, "Score", tostring(meta.rating) .. " / 10")
    end
    if meta.authors then
        addDisplayLine(lines, "Staff", table.concat(meta.authors, ", "))
    end
    if meta.keywords then
        addDisplayLine(lines, "Genres", table.concat(meta.keywords, ", "))
    end

    local sections = {}
    if #lines > 0 then
        table.insert(sections, { lines = lines })
    end
    if meta.description and #meta.description > 0 then
        table.insert(sections, {
            title = "Description",
            text = meta.description,
        })
    end
    return #sections > 0 and sections or nil
end

local function makeRecord(media)
    if type(media) ~= "table" then
        return {}
    end

    local meta = {
        title = extractPrimaryTitle(media.title),
        authors = extractAuthors(media.staff),
        pubdate = formatStartDate(media.startDate),
        description = cleanText(media.description, true),
        keywords = extractKeywords(media.genres, media.tags),
        rating = formatScore(media.averageScore),
        identifiers = {
            anilist = media.id and tostring(media.id) or nil,
        },
    }

    addCoverCandidates(meta, media)
    meta.display_sections = displaySections(media, meta)
    return meta
end

function AniList.search(query)
    local payload = encodeJson({
        query = SEARCH_QUERY,
        variables = {
            search = query,
        },
    })
    if not payload then
        return nil, "Failed to encode search request"
    end

    local body, err = httpRequest(API_URL, payload)
    if not body then
        return nil, err or "Search request failed"
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, "Failed to parse search results: " .. tostring(decode_err)
    end

    local media_list = data.data and data.data.Page and data.data.Page.media
    if type(media_list) ~= "table" or #media_list == 0 then
        return nil, "No search results found"
    end

    local results = {}
    for _, media in ipairs(media_list) do
        if type(media) == "table" and media.id then
            local meta = makeRecord(media)
            if meta.title then
                table.insert(results, Model.searchResult(AniList, {
                    id = tostring(media.id),
                    title = meta.title,
                    author = meta.authors and table.concat(meta.authors, ", ") or nil,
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

function AniList.fetchDetail(id, search_result)
    if search_result and search_result.meta then
        return Model.record(AniList, search_result.meta)
    end

    local media_id = tonumber(id)
    if not media_id then
        return nil, "Invalid AniList ID"
    end

    local payload = encodeJson({
        query = DETAIL_QUERY,
        variables = {
            id = media_id,
        },
    })
    if not payload then
        return nil, "Failed to encode detail request"
    end

    local body, err = httpRequest(API_URL, payload)
    if not body then
        return nil, err or "Detail request failed"
    end

    local data, decode_err = decodeJson(body)
    if not data then
        return nil, "Failed to parse book details: " .. tostring(decode_err)
    end

    local media = data.data and data.data.Media
    if type(media) ~= "table" then
        return nil, "Book details not found"
    end

    return Model.record(AniList, makeRecord(media))
end

return AniList
