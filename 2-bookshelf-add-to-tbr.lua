-- 2-bookshelf-add-to-tbr.lua
--
-- User patch for the "bookshelf" KOReader plugin: adds an "Add To TBR"
-- toggle button to the book long-press menu (the Edit tab of the tabbed
-- book-detail popup), sitting between Favourite and Remove from history
-- in the same row. Works exactly like the Favourite button next to it,
-- but against the TARGET_COLLECTION_NAME collection below instead of the
-- built-in Favourites one: tap to add the book to that collection, tap
-- again to remove it. The collection is created automatically on first
-- use if it doesn't already exist.
--
-- The Favourite / Remove-from-history row is a hand-built, pixel-tuned
-- two-cell widget (not a generic button list). Rather than appending a
-- brand new row after it -- which changes the tab's total content height
-- without the popup's already-computed scroll geometry knowing about it,
-- and visibly breaks the layout -- this patch REPLACES that row in place
-- with a 3-cell version at the SAME overall width/height the original
-- row measured at. Same footprint in, same footprint out, so nothing
-- downstream needs to resize.
--
-- If the plugin's internals change upstream and that row can no longer be
-- found, this patch just logs a warning and leaves the tab untouched
-- rather than risking a broken layout. If a future bookshelf.koplugin
-- update breaks this patch outright, simplest fix is to just delete this
-- file (or rewrite it against the new code).
--
-- Also adds a cover badge for books in the TBR collection, top-left corner,
-- same spot/size/style as the plugin's own Favourites heart/star badge
-- (see bookshelf_spine_widget.lua's "Favourites star (top-left)" section).
-- Uses its own dedicated glyph (TBR_BADGE_GLYPH below), found via the
-- Icon Browser plugin -- still reuses Favourites' tunable fill colour
-- (colors.favorite_heart) rather than a colour of its own for now.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-bookshelf-add-to-tbr.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

-- Name of the collection the new button toggles membership in. Must match
-- your collection's name exactly (case-sensitive) -- edit this if yours is
-- spelled differently.
local TARGET_COLLECTION_NAME = "To Be Read"

-- Cover-badge glyph: "tag-heart" (Nerd Font / Material Design Icons), picked
-- via the Icon Browser plugin. Same "symbols" font as everything else here.
local TBR_BADGE_GLYPH = "\u{ED89}"

-- Recursively search a widget's array-part children for a leaf TextWidget
-- whose .text matches target_text. Bounded depth so a malformed/unexpected
-- tree can't recurse forever.
local function _containsText(widget, target_text, depth)
    if type(widget) ~= "table" or depth <= 0 then return false end
    if widget.text == target_text then return true end
    for _, child in ipairs(widget) do
        if _containsText(child, target_text, depth - 1) then return true end
    end
    return false
end

-- Find the Favourite/Remove-from-history row inside the Edit tab's body
-- VerticalGroup: a HorizontalGroup with align == "top", exactly 3 array
-- children (fav cell, separator, remove-from-history cell), and a nested
-- TextWidget carrying the localized "Remove from history" label. Returns
-- the row's index within `vg`, or nil if no (unambiguous) match is found.
local function _findFavRemoveRowIndex(vg, remove_history_text)
    local found_idx
    for i, child in ipairs(vg) do
        if type(child) == "table" and child.align == "top" then
            local n = 0
            for _ in ipairs(child) do n = n + 1 end
            if n == 3 and _containsText(child, remove_history_text, 6) then
                if found_idx then
                    -- More than one match -- ambiguous, refuse to guess.
                    return nil
                end
                found_idx = i
            end
        end
    end
    return found_idx
end

local function _installAddToTbrButton()
    local ok, BookshelfWidget = pcall(require, "lib/bookshelf_widget")
    if not ok or not BookshelfWidget then
        return false
    end

    local ok2, err = pcall(function()
        local FrameContainer  = require("ui/widget/container/framecontainer")
        local CenterContainer = require("ui/widget/container/centercontainer")
        local InputContainer  = require("ui/widget/container/inputcontainer")
        local HorizontalGroup = require("ui/widget/horizontalgroup")
        local HorizontalSpan  = require("ui/widget/horizontalspan")
        local LineWidget      = require("ui/widget/linewidget")
        local TextWidget      = require("ui/widget/textwidget")
        local GestureRange    = require("ui/gesturerange")
        local Geom            = require("ui/geometry")
        local Size            = require("ui/size")
        local Blitbuffer      = require("ffi/blitbuffer")
        local Font            = require("ui/font")
        local BFont           = require("lib/bookshelf_fonts")
        local Screen          = require("device").screen
        local UIManager       = require("ui/uimanager")
        local logger          = require("logger")
        local Repo            = require("lib/bookshelf_book_repository")
        local _ = require("lib/bookshelf_i18n").gettext

        local original_build = BookshelfWidget._buildBookEditTab

        ---@diagnostic disable-next-line: duplicate-set-field
        BookshelfWidget._buildBookEditTab = function(self, book, modal, avail_w, avail_h)
            local scroll = original_build(self, book, modal, avail_w, avail_h)

            local ok3, err3 = pcall(function()
                local vg = scroll and scroll[1] and scroll[1][1]
                if not vg then return end

                local remove_history_text = _("Remove from history")
                local idx = _findFavRemoveRowIndex(vg, remove_history_text)
                if not idx then
                    logger.warn("[bookshelf-patch] add-to-tbr: couldn't locate the "
                        .. "Favourite/Remove-from-history row, skipping")
                    return
                end

                local old_row = vg[idx]
                local row_w = old_row:getSize().w
                local row_h = old_row:getSize().h
                local font_size = (modal and modal.font_size) or 20

                local function refresh()
                    self:_rebuild()
                    UIManager:setDirty(self, "ui")
                    if modal and modal.rebuildTab then modal:rebuildTab() end
                end

                -- Same 3-way split as the row it replaces: two separator
                -- lines, three equal cells, adding back up to (approx,
                -- modulo integer-division rounding) the original row_w --
                -- so the row's total footprint doesn't change.
                local sep_w  = Size.line.medium
                local cell_w = math.floor((row_w - 2 * sep_w) / 3)

                local function tappableCell(widget, on_tap)
                    local framed = FrameContainer:new{
                        bordersize = 0, margin = 0, padding = 0,
                        CenterContainer:new{ dimen = Geom:new{ w = cell_w, h = row_h }, widget },
                    }
                    local cell = InputContainer:new{
                        dimen = Geom:new{ w = cell_w, h = row_h }, framed }
                    cell.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = cell.dimen } } }
                    cell.onTap = function() on_tap(); return true end
                    cell.onFocus = function() framed.invert = true; return true end
                    cell.onUnfocus = function() framed.invert = false; return true end
                    return cell
                end

                local row_face = Font:getFace("cfont", font_size)

                -- Favourite cell: same checkbox-glyph + label + toggle
                -- logic as the row this replaces.
                local ReadCollection = require("readcollection")
                local default_coll = ReadCollection.default_collection_name
                local FAV_CHECK_ON  = "\xEE\xA0\xB1" -- U+E831 checkbox-marked
                local FAV_CHECK_OFF = "\xEE\xA0\xB0" -- U+E830 checkbox-blank-outline
                local check_face = BFont:getFace("symbols", font_size + 8)
                local function inFav()
                    local s = ReadCollection:getCollectionsWithFile(book.filepath) or {}
                    return s[default_coll] and true or false
                end
                local function favContent()
                    local glyph = inFav() and FAV_CHECK_ON or FAV_CHECK_OFF
                    return HorizontalGroup:new{ align = "center",
                        TextWidget:new{ text = glyph, face = check_face, fgcolor = Blitbuffer.COLOR_BLACK },
                        HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                        TextWidget:new{ text = _("Favourite"), face = row_face, bold = true },
                    }
                end
                local function favCallback()
                    if inFav() then
                        pcall(function() ReadCollection:removeItem(book.filepath, default_coll) end)
                    else
                        pcall(function() ReadCollection:addItem(book.filepath, default_coll) end)
                    end
                    pcall(function() ReadCollection:write() end)
                    pcall(function() Repo.invalidateFavoritesCache() end)
                    refresh()
                end

                -- Remove-from-history cell: same logic as the row this
                -- replaces.
                local function removeHistoryCallback()
                    pcall(function() require("readhistory"):removeItemByPath(book.filepath) end)
                    pcall(function() Repo.invalidateBookCache("edit-remove-history") end)
                    refresh()
                    UIManager:show(require("ui/widget/notification"):new{
                        text = _("Removed from history"), timeout = 1 })
                end

                -- New: "Add To TBR" cell -- same checkbox-toggle pattern
                -- as Favourite, just pointed at TARGET_COLLECTION_NAME
                -- instead of the built-in Favourites collection. Creates
                -- the collection on first use if it doesn't exist yet
                -- (ReadCollection:addItem errors against an unknown
                -- collection name).
                local function inTarget()
                    local s = ReadCollection:getCollectionsWithFile(book.filepath) or {}
                    return s[TARGET_COLLECTION_NAME] and true or false
                end
                local function targetContent()
                    local glyph = inTarget() and FAV_CHECK_ON or FAV_CHECK_OFF
                    return HorizontalGroup:new{ align = "center",
                        TextWidget:new{ text = glyph, face = check_face, fgcolor = Blitbuffer.COLOR_BLACK },
                        HorizontalSpan:new{ width = Screen:scaleBySize(10) },
                        TextWidget:new{ text = _("Add To TBR"), face = row_face, bold = true },
                    }
                end
                local function targetCallback()
                    if not ReadCollection.coll[TARGET_COLLECTION_NAME] then
                        pcall(function() ReadCollection:addCollection(TARGET_COLLECTION_NAME) end)
                    end
                    if inTarget() then
                        pcall(function() ReadCollection:removeItem(book.filepath, TARGET_COLLECTION_NAME) end)
                    else
                        pcall(function() ReadCollection:addItem(book.filepath, TARGET_COLLECTION_NAME) end)
                    end
                    pcall(function() ReadCollection:write() end)
                    refresh()
                end

                local fav_cell    = tappableCell(favContent(), favCallback)
                local add_cell    = tappableCell(targetContent(), targetCallback)
                local remove_cell = tappableCell(
                    TextWidget:new{ text = _("Remove from history"), face = row_face, bold = true },
                    removeHistoryCallback)
                local sep1 = LineWidget:new{ background = Blitbuffer.COLOR_GRAY,
                    dimen = Geom:new{ w = sep_w, h = row_h } }
                local sep2 = LineWidget:new{ background = Blitbuffer.COLOR_GRAY,
                    dimen = Geom:new{ w = sep_w, h = row_h } }

                vg[idx] = HorizontalGroup:new{ align = "top",
                    fav_cell, sep1, add_cell, sep2, remove_cell }
            end)

            if not ok3 then
                logger.warn("[bookshelf-patch] add-to-tbr: failed to rebuild row:", err3)
            end

            return scroll
        end
    end)

    if not ok2 then
        require("logger").warn("[bookshelf-patch] add-to-tbr: install failed:", err)
        return false
    end
    return true
end

-- Cover-badge patch: monkeypatches SpineWidget:_renderShadowedCard, the
-- function that builds every per-cover overlay (shadow, in-progress /
-- finished bookmark, on-hold pause badge, Favourites star/heart, series
-- badge, bulk-select flag) as an OverlapGroup. Unlike the Edit-tab patch
-- above, OverlapGroup's size comes from its own fixed `dimen` field, NOT
-- from its children -- so appending one more absolutely-positioned child
-- after the original call is safe and can't change the cover's footprint
-- the way appending a row to the Edit tab's VerticalGroup did.
local function _installTbrBadge()
    local ok, SpineWidget = pcall(require, "lib/bookshelf_spine_widget")
    if not ok or not SpineWidget then
        return false
    end

    local ok2, err = pcall(function()
        local CoverProgress = require("lib/bookshelf_cover_progress")
        local Screen        = require("device").screen
        local Size          = require("ui/size")
        local logger        = require("logger")

        -- Tiny formulas duplicated from bookshelf_spine_widget.lua's own
        -- (unexported, file-local) _glyphSize / _glyphLeftInset /
        -- _baseGlyphRenderedH -- so our badge lands at the exact same size
        -- and position as the Favourites badge it sits alongside. Each is
        -- a one-line arithmetic helper, low risk to keep in sync by hand.
        local function _glyphSize(card_w)
            return math.max(Screen:scaleBySize(9), math.floor(card_w * 0.132))
        end
        local function _glyphLeftInset()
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
                -- bulk-select (CornerFlag owns that corner then) and on
                -- the hero card (suppress_favorite_badge).
                if self.is_bulk_selected or self.suppress_favorite_badge or not fp then
                    return
                end
                local rc_ok, rc = pcall(require, "readcollection")
                local coll = rc_ok and rc and rc.coll and rc.coll[TARGET_COLLECTION_NAME]
                if not (coll and coll[fp] ~= nil) then
                    return
                end

                -- Same positioning math as the Favourites heart/star block
                -- in bookshelf_spine_widget.lua, but a bigger scale factor
                -- (0.85 vs their 0.70) -- this is our own local constant, not
                -- shared with bookshelf's own badge, so bumping it only
                -- affects the TBR badge.
                local base_h  = math.floor(_glyphSize(card_w) * 0.85)
                local glyph_h = CoverProgress.badgeSize(base_h)
                local glyph_w = self:_glyphWidth(glyph_h)
                if glyph_w > card_w * 0.4 then return end

                local colors = CoverProgress.resolvedColors()
                local glyph  = TBR_BADGE_GLYPH
                local color  = colors.favorite_heart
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
                    math.floor((CoverProgress.badgeSize(_glyphSize(card_w)) - glyph_h) / 2)
                local x_offset = _glyphLeftInset() - halo_w + center_shift
                outlined.overlap_offset = { x_offset, y_offset }
                overlap[#overlap + 1] = outlined

                -- Newer bookshelf versions (#138-era "opening effect") repaint
                -- only the overhanging badge glyphs it knows about -- tracked in
                -- self._overhang_glyph_widgets -- on top of the tap-to-open flex
                -- animation; anything not in that list gets wiped by the ring
                -- erase and only reappears on the next full redraw. Registering
                -- our own badge the same way keeps it from flickering during
                -- that animation. Harmless no-op on older versions that don't
                -- read this field at all -- nothing ever consumes it there.
                self._overhang_glyph_widgets = self._overhang_glyph_widgets or {}
                table.insert(self._overhang_glyph_widgets, outlined)
            end)

            if not ok3 then
                logger.warn("[bookshelf-patch] add-to-tbr: failed to draw cover badge:", err3)
            end

            return overlap, card_w, card_h
        end
    end)

    if not ok2 then
        require("logger").warn("[bookshelf-patch] add-to-tbr: badge install failed:", err)
        return false
    end
    return true
end

if not _installAddToTbrButton() then
    -- bookshelf.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it) -- retry once, shortly after
    -- startup finishes, instead of silently never patching.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not _installAddToTbrButton() then
            require("logger").warn("[bookshelf-patch] add-to-tbr: bookshelf.koplugin not found, skipping")
        end
    end)
end

if not _installTbrBadge() then
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not _installTbrBadge() then
            require("logger").warn("[bookshelf-patch] add-to-tbr: bookshelf.koplugin not found, skipping badge")
        end
    end)
end
