-- 2-bookshelf-add-to-tbr.lua
--
-- User patch for the "bookshelf" KOReader plugin: an "Add to TBR" action in
-- the book long-press popup, plus a cover badge for books in the
-- TARGET_COLLECTION_NAME collection below.
--
-- The action toggles the book's membership in that collection: it reads
-- "Add to TBR" when the book isn't in it and "Remove from TBR" when it is.
-- The collection is created automatically on first use if it doesn't exist.
--
-- It is registered through core KOReader's FileManager:addFileDialogButtons,
-- the hook plugins use to add buttons to the long-press file dialog.
-- Bookshelf 6.x turns every button registered there into a card in its book
-- popup's Actions grid (see its lib/bookshelf_plugin_button.lua; the
-- `bookshelf_icon` field picks the card's glyph), and KOReader's own file
-- browser shows it in its long-press menu as well. Earlier versions of this
-- patch rebuilt the Favourite / Remove-from-history row inside bookshelf's
-- Edit tab by hand; bookshelf 6.x replaced that row with the Actions grid,
-- so the patch lost its button. The core hook doesn't depend on bookshelf's
-- layout at all, so a redesign of the popup can't break it again.
--
-- The cover badge sits top-left, same spot, size and style as bookshelf's own
-- Favourites heart/star badge (see bookshelf_spine_widget.lua's "Favourites
-- star (top-left)" section). Uses its own glyph (TBR_BADGE_GLYPH below,
-- found via the Icon Browser plugin) and reuses Favourites' tunable fill
-- colour (colors.favorite_heart).
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-bookshelf-add-to-tbr.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

-- Name of the collection the action toggles membership in. Must match your
-- collection's name exactly (case-sensitive). 2-tbr-finish-prompt.lua uses
-- the same name: edit both if you rename it.
local TARGET_COLLECTION_NAME = "To Be Read"

-- "tag-heart" (Nerd Font / Material Design Icons), picked via the Icon
-- Browser plugin. Used for both the cover badge and the action card's icon.
-- It sits in the symbols font's private use area (U+E000 to U+F8FF), which
-- is what bookshelf requires of a card icon.
local TBR_BADGE_GLYPH = "\u{ED89}"

-- The registration's id. Bookshelf keys the card's place in a user-arranged
-- Actions grid by it, so keep it stable.
local ACTION_ID = "user_patch_add_to_tbr"

local logger = require("logger")
local _ = require("gettext")

local LOG_PREFIX = "[bookshelf-patch] add-to-tbr:"

-- ── The action ──────────────────────────────────────────────────────────

local function _isInTarget(ReadCollection, file)
    local s = ReadCollection:getCollectionsWithFile(file) or {}
    return s[TARGET_COLLECTION_NAME] and true or false
end

-- Adds the file to the collection, or takes it out. Returns true when the
-- book is in the collection afterwards.
local function _toggle(ReadCollection, file)
    if not ReadCollection.coll[TARGET_COLLECTION_NAME] then
        -- addItem errors against an unknown collection name.
        ReadCollection:addCollection(TARGET_COLLECTION_NAME)
    end
    local now_in
    if _isInTarget(ReadCollection, file) then
        -- no_write: core's removeItem saves with a table keyed by the
        -- literal string "collection_name", which skips this collection.
        -- write() below saves every collection instead.
        ReadCollection:removeItem(file, TARGET_COLLECTION_NAME, true)
        now_in = false
    else
        ReadCollection:addItem(file, TARGET_COLLECTION_NAME)
        now_in = true
    end
    ReadCollection:write()
    return now_in
end

-- The shelf behind the popup draws the cover badge, so it has to be rebuilt
-- after a toggle. Bookshelf only redraws the popup itself after a card from
-- another plugin runs. One rebuild 0.4 s after the last tap, the same delay
-- bookshelf's own popup actions use (shelfSoon in
-- lib/bookshelf_widget_book_popup.lua): a whole shelf takes a noticeable
-- moment to rebuild on an e-ink device, so quick repeated taps share one.
local _shelf_rebuild
local function _rebuildShelfSoon(UIManager)
    if not _shelf_rebuild then
        _shelf_rebuild = function()
            local ok, BookshelfWidget = pcall(require, "lib/bookshelf_widget")
            -- BookshelfWidget.live is the shelf currently open, nil when none.
            local bw = ok and type(BookshelfWidget) == "table" and BookshelfWidget.live
            if bw and bw._rebuild and UIManager:isWidgetShown(bw) then
                bw:_rebuild()
                UIManager:setDirty(bw, "ui")
            end
        end
    end
    UIManager:unschedule(_shelf_rebuild)
    UIManager:scheduleIn(0.4, _shelf_rebuild)
end

-- Closes KOReader's own long-press file dialog when that's where the tap came
-- from (bookshelf's popup stays open and redraws itself). Returns true when
-- it closed one.
local function _closeCoreFileDialog(UIManager)
    local ok, FileManager = pcall(require, "apps/filemanager/filemanager")
    local fm = ok and FileManager and FileManager.instance
    local dialog = fm and fm.file_chooser and fm.file_chooser.file_dialog
    if dialog and UIManager:isWidgetShown(dialog) then
        UIManager:close(dialog)
        return true
    end
    return false
end

-- The row function KOReader (and bookshelf) calls each time it builds a
-- long-press menu for `file`. Returns one row holding one button, or nil to
-- add nothing (folders, missing files, non-documents).
local function _tbrRow(file, is_file)
    if not is_file or type(file) ~= "string" then return nil end
    local ok, row = pcall(function()
        local lfs = require("libs/libkoreader-lfs")
        if lfs.attributes(file, "mode") ~= "file" then return nil end
        local DocumentRegistry = require("document/documentregistry")
        if not DocumentRegistry:hasProvider(file) then return nil end

        local ReadCollection = require("readcollection")
        local in_target = _isInTarget(ReadCollection, file)
        return {
            {
                text = in_target and _("Remove from TBR") or _("Add to TBR"),
                bookshelf_icon = TBR_BADGE_GLYPH,
                callback = function()
                    local UIManager = require("ui/uimanager")
                    -- State is read again here, not taken from when the menu
                    -- was built, in case it changed in between.
                    local ok2, now_in = pcall(_toggle, ReadCollection, file)
                    if not ok2 then
                        logger.warn(LOG_PREFIX, "toggle failed:", now_in)
                        return
                    end
                    if _closeCoreFileDialog(UIManager) then
                        -- The core dialog is gone, so say what happened.
                        UIManager:show(require("ui/widget/notification"):new{
                            text = now_in and _("Added to TBR") or _("Removed from TBR"),
                        })
                    end
                    _rebuildShelfSoon(UIManager)
                end,
            },
        }
    end)
    if not ok then
        logger.warn(LOG_PREFIX, "building the action failed:", row)
        return nil
    end
    return row
end

-- Registers on the FileManager class. This patch runs before any FileManager
-- exists, and an instance that registers its own buttons later (KOAssistant
-- does) appends to the class's list rather than making its own, so one
-- registration reaches every instance. Bookshelf reads the instance's list
-- first and the class's second (BookshelfWidget:_fileDialogPluginRows).
local function _installTbrAction()
    local ok, err = pcall(function()
        local FileManager = require("apps/filemanager/filemanager")
        FileManager:addFileDialogButtons(ACTION_ID, _tbrRow)
        -- In case an instance already made a list of its own before this ran.
        local fm = FileManager.instance
        if fm and rawget(fm, "file_dialog_added_buttons")
                and fm.file_dialog_added_buttons ~= FileManager.file_dialog_added_buttons then
            fm:addFileDialogButtons(ACTION_ID, _tbrRow)
        end
    end)
    if not ok then
        logger.warn(LOG_PREFIX, "action install failed:", err)
    end
end

-- ── The cover badge ─────────────────────────────────────────────────────
--
-- Wraps SpineWidget:_renderShadowedCard, the function that builds every
-- per-cover overlay (shadow, in-progress / finished bookmark, on-hold pause
-- badge, Favourites heart/star, series badge, bulk-select flag) as an
-- OverlapGroup. OverlapGroup's size comes from its own fixed `dimen` field,
-- not from its children, so appending one more absolutely-positioned child
-- after the original call can't change the cover's footprint.
local function _installTbrBadge()
    local ok, SpineWidget = pcall(require, "lib/bookshelf_spine_widget")
    if not ok or not SpineWidget then
        return false
    end

    local ok2, err = pcall(function()
        local CoverProgress  = require("lib/bookshelf_cover_progress")
        local FrameContainer = require("ui/widget/container/framecontainer")
        local Screen         = require("device").screen
        local Size           = require("ui/size")
        local ok_sp, Space   = pcall(require, "lib/bookshelf_space")
        if not ok_sp then Space = nil end

        -- Copies of bookshelf_spine_widget.lua's own file-local helpers
        -- (_markWidth, _glyphSize, _glyphLeftInset, _baseGlyphRenderedH) as
        -- of bookshelf 6.9.0, so the badge lands at the same size and place
        -- as the Favourites badge beside it. Each is a line or two of
        -- arithmetic; re-check them against that file when bookshelf updates.
        --
        -- Marks are sized from a "mark width": the card's width, or the width
        -- a 2:3 cover of the card's height would have when that is wider, or
        -- one taken from the shelf's reference height (mark_ref_h).
        local MARK_ASPECT = 2 / 3
        local function _markWidth(card_w, card_h, ref_h)
            if ref_h and ref_h > 0 then return math.floor(ref_h * MARK_ASPECT) end
            if card_h and card_h > 0 then return math.max(card_w, math.floor(card_h * MARK_ASPECT)) end
            return card_w
        end
        local function _glyphSize(mark_w)
            return math.max(Screen:scaleBySize(9), math.floor(mark_w * 0.132))
        end
        local function _glyphLeftInset()
            -- lib/bookshelf_space keeps spacing from growing with a DPI
            -- override; older bookshelf versions used KOReader's Size.
            if Space then return Space.padding.small + Space.px(2) end
            return Size.padding.small + Screen:scaleBySize(2)
        end
        local function _baseGlyphRenderedH(glyph_char, base_h, glyph_h, scaled_widget_h, face_name)
            if base_h == glyph_h then return scaled_widget_h end
            return CoverProgress.glyphRenderedH(glyph_char, base_h, face_name)
        end

        local original_render = SpineWidget._renderShadowedCard

        ---@diagnostic disable-next-line: duplicate-set-field
        SpineWidget._renderShadowedCard = function(self, inner)
            local overlap, card_w, card_h = original_render(self, inner)

            local ok3, err3 = pcall(function()
                local fp = self.book and self.book.filepath
                -- Same gates as the stock Favourites badge: skip during
                -- bulk-select (CornerFlag owns that corner then) and on the
                -- hero card (suppress_favorite_badge). A patch's placeholder
                -- drawn with no card gets no marks at all in stock either.
                if self.is_bulk_selected or self.suppress_favorite_badge
                        or self._unframed_placeholder or not fp then
                    return
                end
                local rc_ok, rc = pcall(require, "readcollection")
                local coll = rc_ok and rc and rc.coll and rc.coll[TARGET_COLLECTION_NAME]
                if not (coll and coll[fp] ~= nil) then
                    return
                end

                -- Same positioning math as the Favourites block, but a bigger
                -- scale factor (0.85 vs their 0.70). Our own local constant,
                -- so bumping it only affects the TBR badge.
                local mark_w  = _markWidth(card_w, card_h, self.mark_ref_h)
                local base_h  = math.floor(_glyphSize(mark_w) * 0.85)
                local glyph_h = CoverProgress.badgeSize(base_h)
                local glyph_w = self:_glyphWidth(glyph_h)
                if glyph_w > card_w * 0.4 then return end

                local colors  = CoverProgress.resolvedColors()
                local glyph   = TBR_BADGE_GLYPH
                local color   = colors.favorite_heart
                local halo_w   = 1
                local shadow_d = math.max(halo_w + 2, math.floor(glyph_h * 0.10))
                local widget_h = CoverProgress.glyphRenderedH(glyph, glyph_h, "symbols")
                local outlined = CoverProgress.buildHaloShadowedGlyphWidget(
                    glyph, glyph_h, halo_w, shadow_d, shadow_d,
                    colors.border, color, colors.shadow, "symbols")
                local top_lift = 0.35
                local base_widget_h = _baseGlyphRenderedH(glyph, base_h, glyph_h, widget_h, "symbols")
                local y_offset = -math.floor(base_widget_h * top_lift + 0.5) - halo_w
                local center_shift =
                    math.floor((CoverProgress.badgeSize(_glyphSize(mark_w)) - glyph_h) / 2)
                local x_offset = _glyphLeftInset() - halo_w + center_shift

                -- Wrapped in a zero-chrome FrameContainer, like the stock
                -- Favourites badge. Bookshelf's cover-opening effect repaints
                -- every widget in self._overhang_glyph_widgets on top of its
                -- animation, at the position stored in that widget's dimen.
                -- A FrameContainer stores where it was painted; the bare halo
                -- group doesn't, and its dimen's x/y default to 0, so on its
                -- own it would be repainted at the screen's top-left corner.
                local badge = FrameContainer:new{
                    bordersize = 0,
                    padding    = 0,
                    outlined,
                }
                badge.overlap_offset = { x_offset, y_offset }
                overlap[#overlap + 1] = badge
                self._overhang_glyph_widgets = self._overhang_glyph_widgets or {}
                table.insert(self._overhang_glyph_widgets, badge)
            end)

            if not ok3 then
                logger.warn(LOG_PREFIX, "failed to draw cover badge:", err3)
            end

            return overlap, card_w, card_h
        end
    end)

    if not ok2 then
        logger.warn(LOG_PREFIX, "badge install failed:", err)
        return false
    end
    return true
end

-- The action needs only core KOReader, so it installs right away.
_installTbrAction()

if not _installTbrBadge() then
    -- bookshelf.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it): retry once, shortly after startup
    -- finishes, instead of silently never patching.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not _installTbrBadge() then
            logger.warn(LOG_PREFIX, "bookshelf.koplugin not found, skipping badge")
        end
    end)
end
