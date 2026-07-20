-- 2-rakuyomi-show-source.lua
--
-- User patch for the "Rakuyomi" KOReader plugin: shows the manga's source
-- (e.g. which scanlation site it's from) on both the Library screen and
-- Search results, in every view mode -- currently missing in Grid mode
-- entirely, and in Base (list) mode too despite the code already assigning
-- it there.
--
-- Grid mode: MenuItemGrid.lua (rakuyomi's own grid-tile widget) only
-- renders a tile's `mandatory` field (the small badge overlay) -- it never
-- renders `post_text` at all, which is where both LibraryView.lua and
-- MangaSearchResults.lua currently put the source name for grid mode (it's
-- silently dropped there). This patch doesn't touch that "wrong field" bug
-- directly; instead it wraps the two item-table builders and adds the
-- source name into `mandatory` itself when the view is in grid mode, since
-- that's the field the grid tile actually displays -- same "Source · date
-- 🔔count" pattern Library's own Cover mode already uses.
--
-- Base mode: post_text (which already correctly holds the source name here)
-- only gets painted by core's stock MenuItem widget when single_line=true,
-- which is normally decided automatically per item from font size vs. row
-- height -- with these screens' current font settings that check comes out
-- false, so the already-correct text just never renders. This patch forces
-- single_line on for base mode specifically, which also means titles get
-- capped to one line (ellipsis-truncated if long) instead of wrapping to
-- two -- an accepted trade-off.
--
-- Search's Cover mode has its own separate gap (source assigned to a field
-- Cover mode doesn't read at all) -- left alone since it's not in regular
-- use.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-show-source.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")
local lfs    = require("libs/libkoreader-lfs")

local LOG_PREFIX = "[rakuyomi-patch] show-source:"

local State = { path_added = false }

-- Rakuyomi's own top-level modules (LibraryView, MangaSearchResults, Icons,
-- ...) aren't namespaced -- its own main.lua requires them bare (e.g.
-- require("LibraryView")), relying on KOReader's plugin loader having
-- already added rakuyomi.koplugin's own directory to package.path. From
-- outside the plugin (this patch), that's only true once Rakuyomi has
-- actually loaded -- same race BookLoadCover Plus hits against CoverBrowser,
-- same fix: add the directory ourselves if it's not already resolvable.
local function addRakuyomiToPackagePath()
    if State.path_added then return end
    local plugin_path = "plugins/rakuyomi.koplugin"
    if lfs.attributes(plugin_path, "mode") ~= "directory" then return end
    package.path = plugin_path .. "/?.lua;" .. package.path
    State.path_added = true
end

local function requireRakuyomiModule(name)
    local ok, mod = pcall(require, name)
    if ok and mod then return mod end
    addRakuyomiToPackagePath()
    local ok2, mod2 = pcall(require, name)
    if ok2 and mod2 then return mod2 end
    return nil
end

-- The grid tile's badge font size comes from self.items_mandatory_font_size
-- (an override field read by patch/MenuCustom.lua when it builds each tile,
-- right after our wrapped function returns), defaulting to font_size - 4
-- when unset. Now that the badge carries source + date + unread count in
-- grid mode, shrink it a bit further there -- and explicitly reset it to
-- nil the rest of the time, since `self` is the same long-lived instance
-- across view-mode switches and a leftover override would wrongly shrink
-- Cover mode's badge too after switching away from grid.
local function adjustGridBadgeFontSize(self, in_grid_mode)
    if in_grid_mode then
        self.items_mandatory_font_size = math.max(10, self.font_size - 6)
    else
        self.items_mandatory_font_size = nil
    end
end

-- Base mode ALREADY sets post_text = manga.source.name (see LibraryView.lua/
-- MangaSearchResults.lua's own item-table builders) -- it's just never
-- painted, because core ui/widget/menu.lua's MenuItem only builds a
-- post_text widget when single_line=true (menu.lua:180), and that flag is
-- normally decided per-item from font size vs. row height (menu.lua:143-156)
-- -- with these plugins' current font settings, that auto-check comes out
-- false, so the already-correct source-name text never renders. Forcing
-- self.single_line = true here (read by core at the point it constructs
-- each item, ui/widget/menu.lua:1115) skips that auto-check entirely.
-- Trade-off: it also caps the title to one line (ellipsis-truncated if
-- long) instead of letting it wrap to two -- accepted per user request.
-- Reset to nil outside base mode so Cover/Grid (which go through
-- MenuCustom's own item classes, not this stock path) are unaffected.
local function adjustSingleLineForBaseMode(self, in_base_mode)
    self.single_line = in_base_mode or nil
end

-- Folds the source name into item.mandatory (the grid tile's badge text),
-- alongside whatever the original builder already put there (last-read
-- date, unread bell) -- same "Source · ..." ordering Library's own Cover
-- mode already uses, via Icons.DOT as the separator.
local function withSourceInMandatory(item, Icons)
    local manga = item.manga
    local source_name = manga and manga.source and manga.source.name
    if not source_name or source_name == "" then return end

    if item.mandatory and item.mandatory ~= "" then
        item.mandatory = source_name .. "  " .. Icons.DOT .. "  " .. item.mandatory
    else
        item.mandatory = source_name
    end
end

local function installLibraryViewPatch()
    local LibraryView = requireRakuyomiModule("LibraryView")
    local Icons = requireRakuyomiModule("Icons")
    if not LibraryView or not Icons then return false end

    local ok, err = pcall(function()
        if LibraryView._original_generateItemTableFromMangas_rakuyomi_patch then return end
        local original = LibraryView.generateItemTableFromMangas
        LibraryView._original_generateItemTableFromMangas_rakuyomi_patch = original

        ---@diagnostic disable-next-line: duplicate-set-field
        LibraryView.generateItemTableFromMangas = function(self, mangas)
            local item_table = original(self, mangas)

            local ok2, err2 = pcall(function()
                local mode = self:getLibraryViewMode()
                adjustGridBadgeFontSize(self, mode == "grid")
                adjustSingleLineForBaseMode(self, mode == "base")
                if mode ~= "grid" then return end
                for _, item in ipairs(item_table) do
                    withSourceInMandatory(item, Icons)
                end
            end)
            if not ok2 then
                logger.warn(LOG_PREFIX, "LibraryView grid patch failed:", err2)
            end

            return item_table
        end
    end)

    if not ok then
        logger.warn(LOG_PREFIX, "failed to patch LibraryView:", err)
        return false
    end
    return true
end

local function installSearchResultsPatch()
    local MangaSearchResults = requireRakuyomiModule("MangaSearchResults")
    local Icons = requireRakuyomiModule("Icons")
    if not MangaSearchResults or not Icons then return false end

    local ok, err = pcall(function()
        if MangaSearchResults._original_generateItemTableFromSearchResults_rakuyomi_patch then return end
        local original = MangaSearchResults.generateItemTableFromSearchResults
        MangaSearchResults._original_generateItemTableFromSearchResults_rakuyomi_patch = original

        ---@diagnostic disable-next-line: duplicate-set-field
        MangaSearchResults.generateItemTableFromSearchResults = function(self, results)
            local item_table = original(self, results)

            local ok2, err2 = pcall(function()
                local mode = self.search_view_mode
                adjustGridBadgeFontSize(self, mode == "grid")
                adjustSingleLineForBaseMode(self, mode == "base")
                if mode ~= "grid" then return end
                for _, item in ipairs(item_table) do
                    withSourceInMandatory(item, Icons)
                end
            end)
            if not ok2 then
                logger.warn(LOG_PREFIX, "MangaSearchResults grid patch failed:", err2)
            end

            return item_table
        end
    end)

    if not ok then
        logger.warn(LOG_PREFIX, "failed to patch MangaSearchResults:", err)
        return false
    end
    return true
end

local function installAll()
    local a = installLibraryViewPatch()
    local b = installSearchResultsPatch()
    return a and b
end

if not installAll() then
    -- rakuyomi.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it) -- retry once, shortly after
    -- startup finishes, instead of silently never patching. Idempotency
    -- guards above make re-running installAll() safe even if one of the
    -- two already succeeded on the first attempt.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not installAll() then
            logger.warn(LOG_PREFIX, "rakuyomi.koplugin not found or not fully patched, giving up")
        end
    end)
end
