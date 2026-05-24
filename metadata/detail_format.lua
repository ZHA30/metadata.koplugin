local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../i18n/po.lua")
local T = require("ffi/util").template
local Device = require("device")
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")

local DetailFormat = {}
local Screen = Device.screen

local function valueText(value)
    if type(value) == "table" then
        return table.concat(value, ", ")
    end
    return value
end

local function appendMetaLine(lines, label, value)
    local text = valueText(value)
    if text and #text > 0 then
        table.insert(lines, TextBoxWidget.PTF_BOLD_START .. label .. TextBoxWidget.PTF_BOLD_END .. ": " .. text)
    end
end

local function appendDisplaySections(lines, display_sections)
    if type(display_sections) ~= "table" or #display_sections == 0 then
        return false
    end

    for section_index, section in ipairs(display_sections) do
        if section_index > 1 then
            table.insert(lines, "")
        end
        if section.title and #section.title > 0 then
            table.insert(lines, TextBoxWidget.PTF_BOLD_START .. section.title .. TextBoxWidget.PTF_BOLD_END)
            table.insert(lines, "────────────────")
        end
        if type(section.lines) == "table" then
            for item_index = 1, #section.lines do
                local item = section.lines[item_index]
                if type(item) == "table" then
                    appendMetaLine(lines, item.label, item.value)
                else
                    table.insert(lines, tostring(item))
                end
            end
        end
        if section.text and #section.text > 0 then
            table.insert(lines, section.text)
        end
    end

    return true
end

function DetailFormat.formatMetaText(meta)
    local lines = { TextBoxWidget.PTF_HEADER }
    if appendDisplaySections(lines, meta.display_sections) then
        return table.concat(lines, "\n")
    end

    appendMetaLine(lines, _("Title"), meta.title)
    appendMetaLine(lines, _("Authors"), meta.authors)
    appendMetaLine(lines, _("Series"), meta.series)
    appendMetaLine(lines, _("Publisher"), meta.publisher)
    appendMetaLine(lines, _("Published"), meta.pubdate)
    appendMetaLine(lines, _("ISBN"), meta.identifiers and meta.identifiers.isbn)
    if meta.rating then
        appendMetaLine(lines, _("Rating"), T(_("%1 / 10"), meta.rating))
    end
    if meta.keywords and #meta.keywords > 0 then
        appendMetaLine(lines, _("Tags"), table.concat(meta.keywords, ", "))
    end
    if meta.description and #meta.description > 0 then
        table.insert(lines, "")
        table.insert(lines, "────────────────")
        table.insert(lines, TextBoxWidget.PTF_BOLD_START .. _("Description") .. TextBoxWidget.PTF_BOLD_END)
        table.insert(lines, "────────────────")
        table.insert(lines, meta.description)
    end
    return table.concat(lines, "\n")
end

function DetailFormat.formatDetailTitle(query, index, total)
    if total <= 1 then
        return query
    end

    local suffix = T(_("%1 (%2/%3)"), "", index, total)
    local title_face = Font:getFace("x_smalltfont")
    local viewer_width = Screen:getWidth() - Screen:scaleBySize(30)
    local icon_size = Screen:scaleBySize(G_defaults:readSetting("DGENERIC_ICON_SIZE") * 0.6)
    local reserved_icon_width = icon_size + Screen:scaleBySize(11)
    local title_width = viewer_width - 2 * Size.padding.large - 2 * reserved_icon_width
    local suffix_width = RenderText:sizeUtf8Text(0, false, title_face, suffix, false).x
    local query_width = RenderText:sizeUtf8Text(0, false, title_face, query, false).x
    local query_max_width = title_width - suffix_width

    if query_width <= query_max_width then
        return query .. suffix
    end
    if query_max_width <= RenderText:getEllipsisWidth(title_face) then
        return suffix
    end
    return RenderText:truncateTextByWidth(query, title_face, query_max_width, false) .. suffix
end

function DetailFormat.makeDetailState(detail_state, index)
    local results = detail_state.results or {}
    return {
        query = detail_state.query,
        results = results,
        index = index,
        result = results[index],
        cache = detail_state.cache,
    }
end

return DetailFormat
