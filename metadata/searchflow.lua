local _ = require("metadata.i18n")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local InputDialog = require("ui/widget/inputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local RadioButtonTable = require("ui/widget/radiobuttontable")
local InfoMessage = require("ui/widget/infomessage")
local MetadataProviders = require("metadata.providers")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local MetadataDetail = require("metadata.detail")
local MetadataSettings = require("metadata.settings")
local MetadataWriter = require("metadata.writer")

local SearchFlow = {}

local function copySearchState(state)
    if type(state) ~= "table" then
        return nil
    end
    return {
        file = state.file,
        book_props = state.book_props,
        query = state.query,
        provider_id = state.provider_id,
    }
end

local function defaultSearchQuery(file, book_props)
    local original_props = MetadataWriter.getOriginalProps(file)
    local title = original_props and original_props.title
    if not title or #title == 0 then
        title = book_props and book_props.title
    end
    if not title or #title == 0 then
        title = file:match("([^/]+)%.[^/]+$") or file:match("([^/]+)$") or ""
    end
    return title
end

local function scheduleRestoreSearch(self, state)
    local search_state = copySearchState(state)
    if not search_state then
        return
    end
    local request_token = self.metadata_request_token
    UIManager:nextTick(function()
        if self:isMetadataRequestActive(request_token) then
            self:startSearch(
                search_state.file,
                search_state.book_props,
                search_state.query,
                search_state.provider_id
            )
        end
    end)
end

local function showResultsMenu(self, detail_state, file, book_props)
    local results = detail_state.results or {}
    if #results == 0 then
        return
    end

    local buttons = {}
    for index, item in ipairs(results) do
        local result = item
        local title = result.title or _("Unknown")
        local detail = ""
        if result.author and #result.author > 0 then
            detail = (#detail > 0 and detail .. "\n" or "") .. result.author
        end
        if result.rating then
            detail = (#detail > 0 and detail .. "\n" or "") .. T(_("Rating: %1 / 10"), result.rating)
        end
        local callback = function()
            self:closeMetadataWidget("results_dialog")
            self:fetchAndShowDetail(MetadataDetail.makeDetailState(detail_state, index), file, book_props)
        end
        table.insert(buttons, {
            {
                text = title,
                font_size = 18,
                align = "left",
                callback = callback,
            },
            {
                text = #detail > 0 and detail or _("Unknown"),
                font_size = 16,
                align = "left",
                callback = callback,
            },
        })
    end

    self.results_dialog = ButtonDialog:new{
        title = T(_("Results: %1"), detail_state.query or _("Search results")),
        buttons = buttons,
        rows_per_page = { 15, 10, 6 },
        anchor = self.detail_viewer and self.detail_viewer.titlebar and function()
            return self.detail_viewer.titlebar.left_button.image.dimen
        end or nil,
        tap_close_callback = function()
            self.results_dialog = nil
            if not self.detail_viewer then
                scheduleRestoreSearch(self, self.search_return_state)
            end
        end,
    }
    UIManager:show(self.results_dialog)
end

function SearchFlow.attach(Metadata)
    function Metadata:closeMetadataWidget(key)
        local widget = self[key]
        self[key] = nil
        if widget and UIManager:isWidgetShown(widget) then
            UIManager:close(widget)
        end
    end

    function Metadata:showMetadataMessage(text, on_dismiss)
        self:closeMetadataWidget("info_msg")
        local message
        message = InfoMessage:new{
            text = text,
            dismiss_callback = function()
                if self.info_msg == message then
                    self.info_msg = nil
                    if on_dismiss and not self.metadata_closed then
                        on_dismiss()
                    end
                end
            end,
        }
        self.info_msg = message
        UIManager:show(message)
    end

    function Metadata:runMetadataTask(task, text)
        local message = InfoMessage:new{
            text = text,
        }
        self:closeMetadataWidget("info_msg")
        self.info_msg = message
        UIManager:show(message)
        UIManager:forceRePaint()
        local completed, result, err = Trapper:dismissableRunInSubprocess(task, message)
        message.dismiss_callback = nil
        if self.info_msg == message then
            self.info_msg = nil
            if completed then
                UIManager:close(message)
            end
        end
        return completed, result, err
    end

    function Metadata:invalidateMetadataRequests()
        self.metadata_request_token = (self.metadata_request_token or 0) + 1
    end

    function Metadata:beginMetadataRequest()
        if self.metadata_closed then
            return nil
        end
        self:invalidateMetadataRequests()
        return self.metadata_request_token
    end

    function Metadata:isMetadataRequestActive(request_token)
        return request_token ~= nil
            and not self.metadata_closed
            and self.metadata_request_token == request_token
    end

    function Metadata:closeDetailViewerForSwitch()
        if self.detail_viewer then
            self:closeMetadataWidget("detail_viewer")
        end
    end

    function Metadata:cleanupMetadataSession()
        self:closeMetadataWidget("search_dialog")
        self:closeMetadataWidget("info_msg")
        self:closeMetadataWidget("results_dialog")
        self:closeMetadataWidget("detail_viewer")
        MetadataDetail.cleanupInlineCover(self)
    end

    function Metadata:startSearch(file, book_props, initial_query, initial_provider_id)
        if self.metadata_closed then return end
        self:invalidateMetadataRequests()
        self:cleanupMetadataSession()
        local title = initial_query or defaultSearchQuery(file, book_props)
        local enabled_providers = MetadataSettings.getEnabledProviders()
        local selected_provider_id = MetadataSettings.getSearchProviderId(self.search_provider_id, enabled_providers)
        if initial_provider_id then
            for provider_index = 1, #enabled_providers do
                local provider = enabled_providers[provider_index]
                if provider.id == initial_provider_id then
                    selected_provider_id = initial_provider_id
                    break
                end
            end
        end

        local search_dialog
        local function closeSearchDialog()
            if self.search_dialog == search_dialog then
                self.search_dialog = nil
            end
            if search_dialog and UIManager:isWidgetShown(search_dialog) then
                UIManager:close(search_dialog)
            end
        end

        search_dialog = InputDialog:new{
            title = _("Search metadata"),
            input = title,
            buttons = {{
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        self:invalidateMetadataRequests()
                        self.search_return_state = nil
                        closeSearchDialog()
                    end,
                },
                {
                    text = _("Search"),
                    is_enter_default = true,
                    callback = function()
                        local query = search_dialog and search_dialog:getInputText()
                        if not query or #query:gsub("%s+", "") == 0 then
                            return
                        end
                        self.search_provider_id = selected_provider_id
                        self.search_return_state = {
                            file = file,
                            book_props = book_props,
                            query = query,
                            provider_id = selected_provider_id,
                        }
                        closeSearchDialog()
                        self:doSearch(query, file, book_props, selected_provider_id)
                    end,
                },
            }},
        }

        local radio_buttons = {}
        for provider_index = 1, #enabled_providers do
            local provider = enabled_providers[provider_index]
            table.insert(radio_buttons, {{
                text = provider.name,
                provider = provider.id,
                checked = provider.id == selected_provider_id,
            }})
        end
        if #radio_buttons > 0 then
            search_dialog:addWidget(RadioButtonTable:new{
                width = search_dialog:getAddedWidgetAvailableWidth(),
                radio_buttons = radio_buttons,
                button_single_line = true,
                button_select_callback = function(btn_entry)
                    selected_provider_id = btn_entry.provider
                    self.search_provider_id = selected_provider_id
                end,
                parent = search_dialog,
                show_parent = search_dialog,
            })
        end

        self.search_dialog = search_dialog
        UIManager:show(search_dialog)
        search_dialog:onShowKeyboard()
    end

    function Metadata:doSearch(query, file, book_props, provider_id)
        local request_token = self:beginMetadataRequest()
        if not request_token then
            return
        end
        NetworkMgr:runWhenOnline(function()
            if self:isMetadataRequestActive(request_token) then
                self:_doSearchOnline(request_token, query, file, book_props, provider_id)
            end
        end)
    end

    function Metadata:_doSearchOnline(request_token, query, file, book_props, provider_id)
        if not self:isMetadataRequestActive(request_token) then
            return
        end

        local provider_ids = provider_id and { provider_id } or MetadataSettings.getEnabledProviderIds()
        Trapper:wrap(function()
            local completed, results, err = self:runMetadataTask(function()
                local WorkerProviders = require("metadata.providers")
                return WorkerProviders:search(query, provider_ids)
            end, _("Searching metadata…"))

            if not self:isMetadataRequestActive(request_token) then
                return
            end
            if not completed then
                scheduleRestoreSearch(self, self.search_return_state)
                return
            end
            if not results then
                self:showMetadataMessage(T(_("Search failed: %1"), err or _("unknown error")), function()
                    scheduleRestoreSearch(self, self.search_return_state)
                end)
                return
            end
            self:showResults(results, file, book_props, query)
        end)
    end

    function Metadata:showResults(results, file, book_props, query)
        if self.metadata_closed then
            return
        end
        if #results == 0 then
            self:showMetadataMessage(_("No search results found"), function()
                scheduleRestoreSearch(self, self.search_return_state)
            end)
            return
        end

        self:closeMetadataWidget("detail_viewer")
        MetadataDetail.cleanupInlineCover(self)
        self:fetchAndShowDetail({
            query = query,
            results = results,
            index = 1,
            result = results[1],
            cache = {},
        }, file, book_props)
    end

    function Metadata:fetchAndShowDetail(detail_state, file, book_props)
        local request_token = self:beginMetadataRequest()
        if not request_token then
            return
        end

        detail_state.cache = detail_state.cache or {}
        local cached = detail_state.cache[detail_state.index]
        if cached then
            self:closeDetailViewerForSwitch()
            self.inline_cover_path = cached.cover_path
            if self:isMetadataRequestActive(request_token) then
                self:showDetail(cached.meta, file, book_props, detail_state, cached.inline_cover)
            end
            return
        end

        NetworkMgr:runWhenOnline(function()
            if self:isMetadataRequestActive(request_token) then
                self:_fetchAndShowDetailOnline(request_token, detail_state, file, book_props)
            end
        end)
    end

    function Metadata:_fetchAndShowDetailOnline(request_token, detail_state, file, book_props)
        if not self:isMetadataRequestActive(request_token) then
            return
        end

        local result = detail_state.result or detail_state
        Trapper:wrap(function()
            local completed, meta, err = self:runMetadataTask(function()
                local WorkerProviders = require("metadata.providers")
                return WorkerProviders:fetchDetail(result)
            end, _("Loading metadata…"))

            if not self:isMetadataRequestActive(request_token) then
                return
            end
            if not completed then
                if not self.detail_viewer then
                    scheduleRestoreSearch(self, self.search_return_state)
                end
                return
            end
            if not meta then
                self:showMetadataMessage(T(_("Failed to load metadata: %1"), err or _("unknown error")), function()
                    if not self.detail_viewer then
                        if detail_state.results and #detail_state.results > 0 then
                            showResultsMenu(self, detail_state, file, book_props)
                        else
                            scheduleRestoreSearch(self, self.search_return_state)
                        end
                    end
                end)
                return
            end

            local cover_path
            local candidate = MetadataProviders.coverCandidates(meta)[1]
            if candidate then
                local tmp_path = MetadataProviders.coverTempPath(candidate.url, detail_state.index)
                local cover_completed, downloaded_path = self:runMetadataTask(function()
                    return MetadataProviders:downloadCover(meta, detail_state.index, tmp_path)
                end, _("Downloading cover…"))
                if not self:isMetadataRequestActive(request_token) or not cover_completed then
                    os.remove(tmp_path)
                    if self:isMetadataRequestActive(request_token) and not self.detail_viewer then
                        scheduleRestoreSearch(self, self.search_return_state)
                    end
                    return
                end
                cover_path = downloaded_path
                if not cover_path then
                    os.remove(tmp_path)
                end
            end
            self:closeDetailViewerForSwitch()
            local inline_cover = MetadataDetail.makeInlineCoverImage(self, meta, cover_path)
            detail_state.cache[detail_state.index] = {
                meta = meta,
                inline_cover = inline_cover,
                cover_path = inline_cover and inline_cover.cover_path or nil,
            }
            self:showDetail(meta, file, book_props, detail_state, inline_cover)
        end)
    end

    function Metadata:showDetail(meta, file, book_props, detail_state, inline_cover)
        detail_state = detail_state or {}
        local query = detail_state.query or meta.title or _("Book Details")
        local results = detail_state.results or {}
        local index = detail_state.index or 1
        local total = #results
        local title = MetadataDetail.formatDetailTitle(query, index, total)

        local viewer
        viewer = MetadataDetail.Viewer:new{
            title = title,
            text = MetadataDetail.formatMetaText(meta),
            text_type = "metadata",
            show_menu = true,
            images = inline_cover and { inline_cover } or nil,
            buttons_table = {
                {
                    {
                        text = _("Previous"),
                        enabled = total > 1 and index > 1,
                        callback = function()
                            self:fetchAndShowDetail(
                                MetadataDetail.makeDetailState(detail_state, index - 1),
                                file,
                                book_props
                            )
                        end,
                    },
                    {
                        text = _("Apply"),
                        callback = function()
                            MetadataDetail.applyCurrentMetadataAndCover(self, meta, file, book_props)
                        end,
                    },
                    {
                        text = _("Next"),
                        enabled = total > 1 and index < total,
                        callback = function()
                            self:fetchAndShowDetail(
                                MetadataDetail.makeDetailState(detail_state, index + 1),
                                file,
                                book_props
                            )
                        end,
                    },
                },
            },
            close_callback = function()
                if self.detail_viewer ~= viewer then return end
                self.detail_viewer = nil
                local search_state = copySearchState(self.search_return_state)
                self:invalidateMetadataRequests()
                self:closeMetadataWidget("results_dialog")
                MetadataDetail.cleanupInlineCover(self)
                if search_state and not self.metadata_closed then
                    scheduleRestoreSearch(self, search_state)
                end
            end,
        }
        self.detail_viewer = viewer
        self.detail_viewer.onShowMenu = function()
            showResultsMenu(self, detail_state, file, book_props)
        end
        UIManager:show(self.detail_viewer)
    end
end

return SearchFlow
