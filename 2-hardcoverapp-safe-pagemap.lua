local userpatch = require("userpatch")
local logger = require("logger")

local function toInteger(number)
    local as_number = tonumber(number)
    if as_number then
        return math.floor(as_number)
    end
end

local function patchHardcoverPageMapper(_plugin)
    local ok, PageMapper = pcall(require, "hardcover/lib/page_mapper")
    if not ok or type(PageMapper) ~= "table" then
        logger.warn("hardcoverapp patch: unable to load hardcover/lib/page_mapper")
        return
    end

    ---@diagnostic disable-next-line: duplicate-set-field
    function PageMapper:usePageMap()
        local ui = self.ui
        local pagemap = ui and ui.pagemap
        if not pagemap or type(pagemap.wantsPageLabels) ~= "function" then
            return false
        end

        local ok2, wants_page_labels = pcall(pagemap.wantsPageLabels, pagemap)
        if not ok2 then
            return false
        end

        wants_page_labels = not not wants_page_labels
        return wants_page_labels and not pagemap.chars_per_synthetic_page
    end

    ---@diagnostic disable-next-line: duplicate-set-field
    function PageMapper:cachePageMap()
        if not self:usePageMap() then
            return
        end

        local ui = self.ui
        local document = ui and ui.document
        if not document or type(document.getPageMap) ~= "function" then
            self.state.page_map = nil
            return
        end

        local page_map = document:getPageMap()
        if type(page_map) ~= "table" then
            self.state.page_map = nil
            return
        end

        local lookup = {}
        local page_label = 1
        local last_page_label = 1
        local last_page = 1
        local max_page_label = 1

        for _, v in ipairs(page_map) do
            page_label = toInteger(v.label) or page_label

            for i = last_page, v.page, 1 do
                lookup[i] = last_page_label
            end

            lookup[v.page] = page_label
            last_page = v.page
            max_page_label = page_label > max_page_label and page_label or max_page_label
            last_page_label = page_label
        end

        self.state.page_map_range = {
            real_page = max_page_label,
            last_page = last_page,
        }
        self.state.page_map = lookup
    end

    logger.info("hardcoverapp patch applied: PageMapper pagemap/document safety checks")
end

userpatch.registerPatchPluginFunc("hardcoverapp", patchHardcoverPageMapper)
