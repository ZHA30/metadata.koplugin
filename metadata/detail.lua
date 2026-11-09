local _ = require("metadata.i18n")
local T = require("ffi/util").template
local Device = require("device")
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")

local logger = require("logger")
local MetadataSettings = require("metadata.settings")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local Writer = require("metadata.writer")
local TextViewer = require("ui/widget/textviewer")

local Detail = {}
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

function Detail.formatMetaText(meta)
    local lines = { TextBoxWidget.PTF_HEADER }
    appendMetaLine(lines, _("Title"), meta.title)
    appendMetaLine(lines, _("Authors"), meta.authors)
    appendMetaLine(lines, _("Series"), meta.series)
    appendMetaLine(lines, _("Language"), meta.language)
    appendMetaLine(lines, _("Publisher"), meta.publisher)
    appendMetaLine(lines, _("Published"), meta.pubdate)
    appendMetaLine(lines, _("ISBN"), meta.identifiers and meta.identifiers.isbn)
    if meta.rating then
        appendMetaLine(lines, _("Rating"), T(_("%1 / 10"), meta.rating))
    end
    if meta.keywords and #meta.keywords > 0 then
        appendMetaLine(lines, _("Tags"), table.concat(meta.keywords, ", "))
    end
    if meta.display_sections and #meta.display_sections > 0 then
        table.insert(lines, "")
        appendDisplaySections(lines, meta.display_sections)
    end
    if meta.description and #meta.description > 0 then
        table.insert(lines, "")
        table.insert(lines, TextBoxWidget.PTF_BOLD_START .. _("Description") .. TextBoxWidget.PTF_BOLD_END)
        table.insert(lines, meta.description)
    end
    if meta.author_description and #meta.author_description > 0 then
        table.insert(lines, "")
        table.insert(lines, TextBoxWidget.PTF_BOLD_START .. _("About the author") .. TextBoxWidget.PTF_BOLD_END)
        table.insert(lines, meta.author_description)
    end
    return table.concat(lines, "\n")
end

function Detail.formatDetailTitle(query, index, total)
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

function Detail.makeDetailState(detail_state, index)
    local results = detail_state.results or {}
    return {
        query = detail_state.query,
        results = results,
        index = index,
        result = results[index],
        cache = detail_state.cache,
    }
end

local DetailViewer = TextViewer:extend{
    text_type = "metadata",
    text_types = {
        metadata = { font_size = MetadataSettings.DEFAULT_DETAIL_FONT_SIZE },
    },
}

function DetailViewer:init(reinit)
    if self.box_widget then
        self.box_widget:free()
    end
    TextViewer.init(self, reinit)
    if not reinit and self.text_font_size ~= MetadataSettings.getDetailFontSize() then
        self.text_font_size = MetadataSettings.getDetailFontSize()
        self:init(true)
        return
    end
    if self.images then
        local text_widget = self.box_widget
        local image = self.images[1]
        local width = math.floor(text_widget.width * MetadataSettings.getCoverWidthPercent() / 100)
        if image.width ~= width and image.bb then
            image.bb:free()
            image.bb = nil
        end
        image.width = width
        image.height = math.floor(width * 1.4)
        text_widget.images = self.images
        text_widget:_computeTextDimensions()
        text_widget:update()
        self.scroll_widget:resetScroll()
    end
end

Detail.Viewer = DetailViewer

local function broadcastCoverChanged(file)
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
    UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
end

function Detail.cleanupInlineCover(self)
    if self.inline_cover_images then
        for _, image in ipairs(self.inline_cover_images) do
            if image.bb then image.bb:free() end
            if image.hi_bb then image.hi_bb:free() end
            image.bb, image.hi_bb = nil, nil
        end
        self.inline_cover_images = nil
    end
    if self.inline_cover_paths then
        for path in pairs(self.inline_cover_paths) do
            os.remove(path)
        end
        self.inline_cover_paths = nil
        self.inline_cover_path = nil
    end
    if self.inline_cover_path then
        os.remove(self.inline_cover_path)
        self.inline_cover_path = nil
    end
end

function Detail.makeInlineCoverImage(self, meta, tmp_path)
    self.inline_cover_path = nil
    if not tmp_path then
        return nil
    end

    self.inline_cover_paths = self.inline_cover_paths or {}
    self.inline_cover_paths[tmp_path] = true
    self.inline_cover_path = tmp_path

    local image = {
        title = _("Cover image"),
        caption = meta.title,
        width = 280,
        height = 390,
        bb = nil,
        hi_bb = nil,
        cover_path = tmp_path,
    }
    image.load_bb_func = function(highres)
        local width = highres and 640 or image.width
        local height = highres and 880 or image.height
        local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, tmp_path, false, width, height)
        if ok and bb then
            if highres then
                image.hi_bb = bb
                image.hi_width = width
                image.hi_height = height
            else
                image.bb = bb
            end
        end
    end
    self.inline_cover_images = self.inline_cover_images or {}
    table.insert(self.inline_cover_images, image)
    return image
end

function Detail.applyCurrentMetadataAndCover(self, meta, file, book_props)
    local metadata_ok, err = Writer.writeMetadata(meta, file, book_props)
    if not metadata_ok then
        self:showMetadataMessage(err)
        return
    end
    if MetadataSettings.shouldApplyCover() and self.inline_cover_path then
        local success = Writer.writeCover(file, self.inline_cover_path)
        if success then
            broadcastCoverChanged(file)
            self:showMetadataMessage(_("Metadata and cover applied"))
        else
            logger.warn("Metadata: cover apply failed", file, self.inline_cover_path)
            self:showMetadataMessage(_("Metadata applied; cover apply failed"))
        end
    else
        self:showMetadataMessage(_("Metadata applied"))
    end
end

return Detail
