local http = require("socket.http")
local socket = require("socket")
local socketutil = require("socketutil")
local socket_url = require("socket.url")
local htmlparser = require("htmlparser")
local util = require("util")
local Model = require("metadata.model")

local Douban = {
    id = "douban",
    name = "豆瓣",
    cover_referer = "https://book.douban.com/",
}

local USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    .. "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/98.0.4758.102 Safari/537.36"

local SEARCH_URL = "https://www.douban.com/search"
local SUBJECT_URL = "https://book.douban.com/subject/%s/"

local function trim(s)
    return (s or ""):gsub("&nbsp;", " "):gsub("%s+", " "):match("^%s*(.-)%s*$")
end

local function htmlEntitiesToUtf8(s)
    local ok, text = pcall(util.htmlEntitiesToUtf8, s or "")
    return ok and text or (s or "")
end

local function plainText(s, multiline)
    if not s then
        return nil
    end

    local text = htmlEntitiesToUtf8(s)
    if multiline then
        text = text:gsub("</p>%s*<p[^>]*>", "</p>\n<p")
        text = text:gsub("<br%s*/?>", "\n")
    end
    text = text:gsub("<!%-%-[%s%S]-%-%->", " ")
    text = text:gsub("<%s*script[^>]*>[%s%S]-</%s*script%s*>", " ")
    text = text:gsub("<%s*style[^>]*>[%s%S]-</%s*style%s*>", " ")
    if multiline then
        text = text:gsub("<%s*/%s*p%s*>%s*<%s*p[^>]*>", "</p>\n<p>")
        text = text:gsub("<%s*/%s*p%s*>", "\n")
        text = text:gsub("<%s*p[^>]*>", "")
    end
    text = util.htmlToPlainTextIfHtml(text)
    text = htmlEntitiesToUtf8(text)
    text = text:gsub("<!%-%-[%s%S]-%-%->", " ")
    text = text:gsub("<%s*script[^>]*>[%s%S]-</%s*script%s*>", " ")
    text = text:gsub("<%s*style[^>]*>[%s%S]-</%s*style%s*>", " ")
    text = text:gsub("<[^>]+>", " ")
    if multiline then
        text = text:gsub("[ \t\r\f\v]+", " ")
        text = text:gsub(" *\n+ *", "\n")
        text = text:gsub("\n+", "\n")
        text = text:match("^%s*(.-)%s*$")
    else
        text = trim(text)
    end
    text = text:gsub("^[:：]%s*", "")
    return text
end

local function stripTags(s)
    return plainText(s, false)
end

local function cleanLabel(label)
    return plainText(label, false):gsub("：$", ""):gsub(":$", "")
end

local function addDisplayLine(lines, label, value)
    if value and #value > 0 then
        table.insert(lines, {
            label = label,
            value = value,
        })
    end
end

local function addTextSection(sections, title, text)
    if text and #text > 0 then
        table.insert(sections, {
            title = title,
            text = text,
        })
    end
end

local function getAttribute(node, name)
    return node and node.attributes and node.attributes[name]
end

local function addCoverCandidate(candidates, seen, url, label, source)
    if type(url) ~= "string" or url == "" then
        return
    end
    url = htmlEntitiesToUtf8(url)
    if not url:match("^https?://") or seen[url] then
        return
    end
    seen[url] = true
    table.insert(candidates, {
        url = url,
        label = label,
        source = source,
    })
end

local function largerCoverUrl(url)
    if type(url) ~= "string" then
        return nil
    end
    return url:gsub("/view/subject/s/public/", "/view/subject/l/public/")
end

local function parseHtml(html)
    local ok, root = pcall(htmlparser.parse, html, 5000)
    if ok and root then
        return root
    end
end

local function selectNodes(node, selector)
    if not node then
        return {}
    end
    local ok, nodes = pcall(function()
        return node:select(selector)
    end)
    if ok and nodes then
        return nodes
    end
    return {}
end

local function nodeText(node)
    if not node then
        return ""
    end
    local ok, text = pcall(function()
        return node:gettext()
    end)
    return ok and text or ""
end

local function nodeContent(node)
    if not node then
        return ""
    end
    local ok, content = pcall(function()
        return node:getcontent()
    end)
    return ok and content or ""
end

local function extractIntroAfterHeading(html, heading)
    local after_heading = html:match("<span>%s*" .. heading .. "%s*</span>(.*)")
    if not after_heading then
        return nil
    end

    local intro = after_heading:match('<span class="all[^"]*"[^>]*>(.-)</span>')
        or after_heading:match('<span class="short[^"]*"[^>]*>(.-)</span>')
        or after_heading:match('<div class="intro"[^>]*>(.-)</div>')
    return plainText(intro, true)
end

local function cleanDate(date)
    local year = date and date:match("^(%d%d%d%d)")
    if not year then
        return trim(date)
    end

    local parts = {}
    for number in date:sub(5):gmatch("%d+") do
        table.insert(parts, string.format("%02d", tonumber(number)))
        if #parts == 2 then
            break
        end
    end

    return string.format("%s-%s-%s", year, parts[1] or "01", parts[2] or "01")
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

--- Parse Douban search results page.
--- The search page structure (as of 2026):
---   div.result-list > div.result
---     div.pic > a.nbg (onclick contains sid: NNNN)
---     div.content > div.title > h3 > a (title)
---     span.subject-cast (author / publisher / year)
---     span.rating_nums (numeric score)
function Douban.search(query)
    local html, err = httpGet(SEARCH_URL, { cat = "1001", q = query })
    if not html then
        return nil, err or "Search request failed"
    end

    local root = parseHtml(html)
    if not root then
        return nil, "Failed to parse search results"
    end

    local items = selectNodes(root, "div.result-list div.result")
    if #items == 0 then
        return nil, "No search results found"
    end

    local results = {}
    for _, item in ipairs(items) do
        local result = {}

        local nbg_links = selectNodes(item, "a.nbg")
        if #nbg_links > 0 then
            local onclick = getAttribute(nbg_links[1], "onclick") or ""
            local sid = onclick:match("sid: (%d+)")
            if sid then
                result.id = sid
            end
            result.title = plainText(getAttribute(nbg_links[1], "title"), false)
        end

        local cover_imgs = selectNodes(item, "a.nbg img")
        if #cover_imgs > 0 then
            local cover_url = getAttribute(cover_imgs[1], "src")
            result.cover_url = largerCoverUrl(cover_url) or cover_url
            result.cover_thumb_url = cover_url
        end

        local cast_spans = selectNodes(item, "span.subject-cast")
        if #cast_spans > 0 then
            result.author = plainText(nodeText(cast_spans[1]), false)
        end

        local rating_spans = selectNodes(item, "span.rating_nums")
        if #rating_spans > 0 then
            local rating_text = nodeText(rating_spans[1]):match("^%s*(.-)%s*$")
            local rating = tonumber(rating_text)
            if rating then
                result.rating = rating
            end
        end

        if result.id then
            table.insert(results, Model.searchResult(Douban, result))
        end
    end

    if #results == 0 then
        return nil, "No search results found"
    end
    return results
end

--- Parse a single book detail page.
--- Extracts: title, cover_url, authors, publisher, pubdate, series, isbn, rating, tags, description
function Douban.fetchDetail(id, search_result)
    local url = string.format(SUBJECT_URL, id)
    local html, err = httpGet(url)
    if not html then
        return nil, err or "Detail request failed"
    end

    local meta = {}
    local root = parseHtml(html)
    if not root then
        return nil, "Failed to parse book details"
    end

    -- title: <span property="v:itemreviewed">
    local title_nodes = selectNodes(root, "span[property=\"v:itemreviewed\"]")
    if #title_nodes > 0 then
        meta.title = plainText(nodeText(title_nodes[1]), false)
    end

    local subtitle_nodes = selectNodes(root, "span[property=\"v:subtitle\"]")
    local subtitle
    if #subtitle_nodes > 0 then
        subtitle = plainText(nodeText(subtitle_nodes[1]), false)
    end

    local cover_candidates = {}
    local seen_cover_urls = {}

    -- cover: <a class="nbg" href="..."> inside #mainpic
    local cover_nodes = selectNodes(root, "#mainpic a.nbg")
    if #cover_nodes > 0 then
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            getAttribute(cover_nodes[1], "href"),
            "Detail page large image",
            "detail_mainpic_href"
        )
    end

    local cover_img_nodes = selectNodes(root, "#mainpic img")
    if #cover_img_nodes > 0 then
        local img = cover_img_nodes[1]
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            largerCoverUrl(getAttribute(img, "src")),
            "Detail page image",
            "detail_mainpic_img_large"
        )
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            getAttribute(img, "src"),
            "Detail page image",
            "detail_mainpic_img"
        )
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            getAttribute(img, "data-original"),
            "Detail page image",
            "detail_mainpic_data_original"
        )
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            getAttribute(img, "data-src"),
            "Detail page image",
            "detail_mainpic_data_src"
        )
    end

    local og_image = html:match('<meta%s+property="og:image"%s+content="([^"]+)"')
        or html:match("<meta%s+property='og:image'%s+content='([^']+)'")
    addCoverCandidate(cover_candidates, seen_cover_urls, og_image, "OpenGraph image", "detail_og_image")

    if search_result then
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            search_result.cover_url,
            "Search result image",
            "search_result_large"
        )
        addCoverCandidate(
            cover_candidates,
            seen_cover_urls,
            search_result.cover_thumb_url,
            "Search result image",
            "search_result_thumb"
        )
    end

    if #cover_candidates > 0 then
        meta.cover_urls = cover_candidates
        meta.cover_url = cover_candidates[1].url
    end

    -- rating: <strong class="ll rating_num" property="v:average">
    local rating_nodes = selectNodes(root, "strong.ll.rating_num")
    if #rating_nodes > 0 then
        local rating_text = nodeText(rating_nodes[1]):match("^%s*(.-)%s*$")
        local rating = tonumber(rating_text)
        if rating then
            meta.rating = rating
        end
    end

    -- tags: <a class=" tag">, or fallback to JS criteria
    local tag_nodes = selectNodes(root, "a.tag")
    if #tag_nodes > 0 then
        local tags = {}
        for _, node in ipairs(tag_nodes) do
            local tag = plainText(nodeText(node), false)
            if tag and #tag > 0 then
                table.insert(tags, tag)
            end
        end
        meta.keywords = tags
    else
        -- fallback: extract from "criteria = '7:tag1|7:tag2|...'" in page JS
        local criteria = html:match("criteria = '([^']+)'")
        if criteria then
            local tags = {}
            for item in criteria:gmatch("7:([^|]+)") do
                if item:match("^/subject/") then
                    break
                end
                table.insert(tags, plainText(item, false))
            end
            if #tags > 0 then
                meta.keywords = tags
            end
        end
    end

    local display_sections = {}

    -- description: prefer the expanded text when Douban provides both short/all variants.
    local desc_nodes = selectNodes(root, "#link-report span.all div.intro")
    if #desc_nodes == 0 then
        desc_nodes = selectNodes(root, "#link-report div.intro")
    end
    if #desc_nodes > 0 then
        local desc_html = nodeContent(desc_nodes[#desc_nodes])
        meta.description = plainText(desc_html, true)
    end

    -- info section: flat label-value pairs inside <div id="info">
    local info_nodes = selectNodes(root, "#info")
    local info_block = #info_nodes > 0 and nodeContent(info_nodes[1]) or html:match('<div id="info"[^>]*>(.-)</div>')
    if info_block then
        local authors = {}
        local info_lines = {}
        local normalized_info = info_block:gsub("<br%s*/?>", "<br/>") .. "<br/>"

        for entry in normalized_info:gmatch("(.-)<br/>") do
            local label, rest = entry:match('<span class="pl">([^<]+)</span>%s*:?(.*)')
            if label then
                local clean_label = cleanLabel(label)
                rest = stripTags(rest)
                if rest and #rest > 0 then
                    addDisplayLine(info_lines, clean_label, rest)
                    if clean_label:find("作者") then
                        table.insert(authors, rest)
                    elseif not clean_label:find("译者") then
                        if clean_label:find("副标题") and (not subtitle or #subtitle == 0) then
                            subtitle = rest
                        elseif clean_label:find("出版社") then
                            meta.publisher = rest
                        elseif clean_label:find("出版年") then
                            meta.pubdate = cleanDate(rest)
                        elseif clean_label:find("丛书") then
                            meta.series = rest
                        elseif clean_label:find("ISBN") then
                            meta.identifiers = meta.identifiers or {}
                            meta.identifiers.isbn = rest:gsub("%s+", "")
                        elseif clean_label:find("统一书号") then
                            meta.identifiers = meta.identifiers or {}
                            meta.identifiers.isbn = rest:gsub("%s+", "")
                        end
                    end
                end
            end
        end

        if #authors > 0 then
            meta.authors = authors
        end
        if #info_lines > 0 then
            table.insert(display_sections, {
                lines = info_lines,
            })
        end

        -- subtitle: append to title
        if not subtitle or #subtitle == 0 then
            subtitle = info_block:match('<span class="pl">副标题:?</span>%s*:?(.-)<br%s*/?>')
            subtitle = stripTags(subtitle)
        end
        if subtitle and #subtitle > 0 then
            meta.title = (meta.title or "") .. "：" .. subtitle
        end
    end

    addTextSection(display_sections, "内容简介", meta.description)
    addTextSection(display_sections, "作者简介", extractIntroAfterHeading(html, "作者简介"))
    if #display_sections > 0 then
        meta.display_sections = display_sections
    end

    return Model.record(Douban, meta)
end

return Douban
