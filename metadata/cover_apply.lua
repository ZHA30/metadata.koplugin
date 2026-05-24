local _ = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../i18n/po.lua")
local DocSettings = require("docsettings")
local InfoMessage = require("ui/widget/infomessage")
local logger = require("logger")
local MetadataService = require("metadata.service")
local MetadataSettings = require("metadata.settings")
local RenderImage = require("ui/renderimage")
local UIManager = require("ui/uimanager")
local Writer = require("metadata.writer")

local CoverApply = {}

local function broadcastCoverChanged(file)
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
    UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
end

function CoverApply.cleanupInlineCover(self)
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

function CoverApply.makeInlineCoverImage(self, meta, index)
    self.inline_cover_path = nil
    local tmp_path = MetadataService:downloadCover(meta, index)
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
    return image
end

function CoverApply.applyCurrentMetadataAndCover(self, meta, file, book_props)
    local metadata_ok = Writer.writeMetadata(meta, file, book_props)
    if not metadata_ok then
        return
    end
    if MetadataSettings.shouldApplyCover() and self.inline_cover_path then
        local success = DocSettings:flushCustomCover(file, self.inline_cover_path)
        if success then
            broadcastCoverChanged(file)
            UIManager:show(InfoMessage:new{
                text = _("Metadata and cover applied"),
            })
        else
            logger.warn("Metadata: cover apply failed", file, self.inline_cover_path)
            UIManager:show(InfoMessage:new{
                text = _("Metadata applied; cover apply failed"),
            })
        end
    else
        UIManager:show(InfoMessage:new{
            text = _("Metadata applied"),
        })
    end
end

return CoverApply
