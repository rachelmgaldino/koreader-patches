-- 2-opening-title-author.lua
--
-- User patch: changes the "Opening file '...'." message shown while a book
-- is loading (core KOReader, apps/reader/readerui.lua's showReaderCoroutine)
-- to a small bookshelf-styled card showing the book's title and author
-- (plus series, when present) instead of the raw filename.
--
-- Metadata comes from the CoverBrowser plugin's cached book-info database
-- (the same fast, no-need-to-open-the-document lookup bookshelf itself uses
-- to show titles/authors on the shelf grid) -- so this only works for books
-- that have already been scanned/cached at least once. A file never seen
-- before falls back to the stock filename message, completely untouched.
--
-- Same target function BookLoadCover Plus patches (ReaderUI.showReaderCoroutine),
-- and same CoverBrowser package-path trick that patch uses -- both patches
-- wrap independently under their own saved-original field names, so they
-- stack safely regardless of load order.
--
-- STYLING: an adaptation of bookshelf.koplugin's own visual language, not a
-- literal copy of any one dialog (this patch works even without bookshelf
-- installed, so it can't depend on bookshelf's code for its look):
--   - The exact "book cover" card treatment every cover on the shelf gets --
--     thin border, small rounded corners, a real drop shadow behind it
--     (bookshelf's CARD_BORDER / CARD_RADIUS / SHADOW_OFFSET constants and
--     its ShadowRect technique, hardcoded/reimplemented locally here rather
--     than read live, precisely so this doesn't require bookshelf loaded).
--   - The halo badge treatment every cover badge (favourites heart,
--     bookmarks) uses for its icon, reimplemented minimally here (rather
--     than requiring bookshelf's CoverProgress module) so this patch stays
--     usable standalone.
--   - "OPENING" as a small quiet caption above the title rather than a
--     banner -- an earlier pass used a full black header bar, which read as
--     too heavy for a message that's only on screen briefly.
--   - Title as a bold "headline" with author/series as a smaller "byline"
--     underneath, rather than one run-on sentence -- TextWidget can't mix
--     bold/regular inline, and two independently-wrapping widgets sharing
--     one line risks awkward breaks for longer titles.
-- If bookshelf.koplugin happens to be loaded, the icon's accent color
-- follows its live "Border color" setting; otherwise it falls back to
-- plain black.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-opening-title-author.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger          = require("logger")
local UIManager       = require("ui/uimanager")
local lfs             = require("libs/libkoreader-lfs")
local T               = require("ffi/util").template
local _               = require("gettext")
local Blitbuffer      = require("ffi/blitbuffer")
local Font            = require("ui/font")
local Geom            = require("ui/geometry")
local Size            = require("ui/size")
local Screen          = require("device").screen
local FrameContainer  = require("ui/widget/container/framecontainer")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local TextWidget      = require("ui/widget/textwidget")
local OverlapGroup    = require("ui/widget/overlapgroup")
local Widget          = require("ui/widget/widget")

local LOG_PREFIX = "[opening-title-author patch]"

-- "book-open-page-variant" (Nerd Font / Material Design Icons), picked via
-- the Icon Browser plugin.
local OPENING_ICON_GLYPH = "\u{ECD9}"

-- Bookshelf's own book-cover card constants (bookshelf_spine_widget.lua's
-- CARD_RADIUS / CARD_BORDER / SHADOW_OFFSET) -- hardcoded rather than read
-- live so this works without bookshelf loaded.
local CARD_RADIUS   = Screen:scaleBySize(4)
local CARD_BORDER   = Screen:scaleBySize(1)
local SHADOW_OFFSET = Screen:scaleBySize(3)

-- Matches bookshelf's own _shadowGray(): dark gray in day mode, a much
-- darker gray in night mode (night mode inverts the framebuffer at refresh,
-- so this still ends up reading as a shadow rather than a stray highlight).
local function shadowGray()
    if G_reader_settings:isTrue("night_mode") then
        return Blitbuffer.gray(0.15)
    end
    return Blitbuffer.gray(0.5)
end

-- A plain solid rounded-rect painter, used as the shadow layer behind the
-- card -- same technique as bookshelf's own ShadowRect (every cover on the
-- shelf has one of these behind it), reimplemented locally so this patch
-- doesn't need bookshelf loaded.
local ShadowRect = Widget:extend{ width = nil, height = nil }
function ShadowRect:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
end
function ShadowRect:paintTo(bb, x, y)
    bb:paintRoundedRect(x, y, self.width, self.height, shadowGray(), CARD_RADIUS)
end

local State = {
    book_info_manager = nil,
    coverbrowser_path_added = false,
}

local function addCoverBrowserToPackagePath(plugin_path)
    if State.coverbrowser_path_added then return end
    package.path = plugin_path .. "/?.lua;" .. package.path
    State.coverbrowser_path_added = true
end

-- Same lookup path as BookLoadCover Plus's getBookInfoManager(): CoverBrowser
-- isn't on package.path by default, so its directory has to be added before
-- requiring its "bookinfomanager" module.
local function getBookInfoManager()
    if State.book_info_manager then return State.book_info_manager end
    local plugin_path = "plugins/coverbrowser.koplugin"
    if lfs.attributes(plugin_path, "mode") ~= "directory" then
        return nil
    end
    addCoverBrowserToPackagePath(plugin_path)
    local ok, BIM = pcall(require, "bookinfomanager")
    if ok and BIM then
        State.book_info_manager = BIM
    else
        logger.warn(LOG_PREFIX, "failed to load bookinfomanager:", BIM)
    end
    return State.book_info_manager
end

-- Optional: bookshelf's own "Border color" setting, used for the icon halo,
-- if bookshelf.koplugin happens to be installed and loaded. Falls back to
-- plain black otherwise -- this patch works fully standalone either way.
local function getAccentColor()
    local ok, CoverProgress = pcall(require, "lib/bookshelf_cover_progress")
    if ok and CoverProgress and CoverProgress.resolvedColors then
        local ok2, colors = pcall(function() return CoverProgress.resolvedColors() end)
        if ok2 and colors and colors.border then
            return colors.border
        end
    end
    return Blitbuffer.COLOR_BLACK
end

-- Whole-number series indices print without a trailing ".0"; fractional ones
-- (novellas/side-stories, e.g. 2.5) print as-is.
local function formatSeriesIndex(idx)
    if not idx then return nil end
    if idx == math.floor(idx) then
        return tostring(math.floor(idx))
    end
    return tostring(idx)
end

-- Returns { title = "...", byline = "..." } (byline may be "") for filepath,
-- or nil (falls back to the stock filename message) when there's no cached
-- title -- either CoverBrowser isn't installed, or this particular file has
-- never been scanned into its database.
local function buildDisplayInfo(filepath)
    local BIM = getBookInfoManager()
    if not BIM then return nil end

    local ok, bookinfo = pcall(function()
        return BIM:getBookInfo(filepath, true)
    end)
    if not ok then
        logger.warn(LOG_PREFIX, "getBookInfo failed:", bookinfo)
        return nil
    end
    if not bookinfo or not bookinfo.title or bookinfo.title == "" then
        return nil
    end

    local title = bookinfo.title
    local author
    if type(bookinfo.authors) == "string" and bookinfo.authors ~= "" then
        -- authors can be a "\n"-separated multi-value field; first one only,
        -- to keep the byline short.
        author = bookinfo.authors:match("^[^\n]+")
    end

    local series_label
    if type(bookinfo.series) == "string" and bookinfo.series ~= "" then
        local idx_str = formatSeriesIndex(tonumber(bookinfo.series_index))
        series_label = idx_str
            and T(_("%1 #%2"), bookinfo.series, idx_str)
            or bookinfo.series
    end

    local byline
    if series_label and author then
        byline = T(_("(%1), by %2"), series_label, author)
    elseif series_label then
        byline = T(_("(%1)"), series_label)
    elseif author then
        byline = T(_("by %1"), author)
    else
        byline = ""
    end

    return { title = title, byline = byline }
end

-- Halo-outlined glyph: 8 offset copies in halo_color behind one centre copy
-- in accent_color, matching bookshelf_cover_progress.lua's
-- buildHaloShadowedGlyphWidget (minus the drop-shadow layer, unneeded at
-- this size) -- reimplemented locally rather than requiring bookshelf.
--
-- The group's dimen is measured from a real rendered glyph rather than
-- assumed to equal glyph_size: Nerd Font glyphs render taller/wider than
-- their nominal font size (ascent/descent overhead), so a declared box based
-- on glyph_size undersells the true footprint -- the enclosing HorizontalGroup
-- then centers against that too-small box, which is what made the icon look
-- like it was sitting low/bottom-aligned against the text next to it.
local function buildHaloIcon(glyph_size, accent_color)
    local halo_w = 1
    local face = Font:getFace("symbols", glyph_size)
    local probe = TextWidget:new{ text = OPENING_ICON_GLYPH, face = face, fgcolor = Blitbuffer.COLOR_BLACK }
    local glyph_dims = probe:getSize()
    probe:free()

    local group = OverlapGroup:new{
        dimen = Geom:new{ w = glyph_dims.w + 2 * halo_w, h = glyph_dims.h + 2 * halo_w },
    }
    for dy = -halo_w, halo_w do
        for dx = -halo_w, halo_w do
            if dx ~= 0 or dy ~= 0 then
                local halo_glyph = TextWidget:new{
                    text = OPENING_ICON_GLYPH, face = face, fgcolor = Blitbuffer.COLOR_BLACK,
                }
                halo_glyph.overlap_offset = { halo_w + dx, halo_w + dy }
                group[#group + 1] = halo_glyph
            end
        end
    end
    local centre_glyph = TextWidget:new{
        text = OPENING_ICON_GLYPH, face = face, fgcolor = accent_color,
    }
    centre_glyph.overlap_offset = { halo_w, halo_w }
    group[#group + 1] = centre_glyph
    return group
end

-- Builds the bookshelf-styled replacement card: the same treatment every
-- book cover gets on the shelf (thin border, small rounded corners, a real
-- drop shadow behind it) rather than a banner -- "OPENING" is now just a
-- small quiet caption sitting above the title, not its own section.
local function buildOpeningCard(info)
    local accent = getAccentColor()

    local caption = TextWidget:new{
        text = _("OPENING"), face = Font:getFace("cfont", 11), bold = true,
        fgcolor = Blitbuffer.gray(0.5),
    }
    local title_widget = TextWidget:new{
        text = info.title, face = Font:getFace("cfont", 22), bold = true,
        fgcolor = Blitbuffer.COLOR_BLACK,
    }
    local byline_widget
    if info.byline ~= "" then
        byline_widget = TextWidget:new{
            text = info.byline, face = Font:getFace("cfont", 13),
            fgcolor = Blitbuffer.gray(0.5),
        }
    end

    -- VerticalGroup stacks each widget's FULL reported box, which includes
    -- the font's own ascent/descent whitespace -- a VerticalSpan of any size
    -- between two text widgets is negligible next to that, which is why
    -- shrinking it (even to 0) didn't visibly tighten anything. Stacking via
    -- OverlapGroup instead, with each widget's y-offset deliberately pulled
    -- up past the previous one's true measured height, overlaps into that
    -- whitespace on purpose instead of stacking box-to-box.
    local stack_items = { { widget = caption, pull_up = 0 } }
    stack_items[#stack_items + 1] = { widget = title_widget, pull_up = Screen:scaleBySize(2) }
    if byline_widget then
        stack_items[#stack_items + 1] = { widget = byline_widget, pull_up = Screen:scaleBySize(7) }
    end
    local stack_w, y = 0, 0
    for i, item in ipairs(stack_items) do
        local dims = item.widget:getSize()
        if i > 1 then y = y - item.pull_up end
        item.widget.overlap_offset = { 0, y }
        y = y + dims.h
        stack_w = math.max(stack_w, dims.w)
    end
    local text_stack = OverlapGroup:new{ dimen = Geom:new{ w = stack_w, h = y } }
    for _, item in ipairs(stack_items) do
        text_stack[#text_stack + 1] = item.widget
    end

    -- Icon sized off the text block's own height (caption+title+byline) so
    -- it reads as a proper companion to the text rather than a token
    -- afterthought.
    local text_dims = text_stack:getSize()
    local icon_size = math.max(20, math.floor(text_dims.h * 0.5))
    local icon_widget = buildHaloIcon(icon_size, accent)

    local card_row = HorizontalGroup:new{
        align = "center",
        icon_widget,
        HorizontalSpan:new{ width = Size.padding.large },
        text_stack,
    }

    -- The card itself: white background, thin border, small rounded
    -- corners -- CARD_BORDER/CARD_RADIUS, same constants every book cover
    -- on the shelf uses.
    local card = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = CARD_BORDER,
        color = Blitbuffer.COLOR_BLACK,
        radius = CARD_RADIUS,
        margin = 0,
        padding = Size.padding.large,
        card_row,
    }

    -- Drop shadow behind the card, offset down-right -- same ShadowRect
    -- technique bookshelf uses under every cover, composed here via
    -- OverlapGroup (shadow painted first / below, card on top).
    local card_dims = card:getSize()
    local shadow = ShadowRect:new{ width = card_dims.w, height = card_dims.h }
    shadow.overlap_offset = { SHADOW_OFFSET, SHADOW_OFFSET }
    card.overlap_offset = { 0, 0 }

    return OverlapGroup:new{
        dimen = Geom:new{ w = card_dims.w + SHADOW_OFFSET, h = card_dims.h + SHADOW_OFFSET },
        shadow, card,
    }
end

-- Set right before calling through to the original showReaderCoroutine (whose
-- very first action is the "Opening file '...'." UIManager:show call), then
-- consumed by the very next UIManager.show whose widget carries a .text
-- field -- so this doesn't need to reconstruct the original's exact
-- (localized, abbreviated-path) string to match against.
local pending_info = nil

local ok_show, err_show = pcall(function()
    if UIManager._original_show_openingtitle then return end
    local original_show = UIManager.show
    UIManager._original_show_openingtitle = original_show

    ---@diagnostic disable-next-line: duplicate-set-field
    UIManager.show = function(self, widget, ...)
        if pending_info and type(widget) == "table" and widget.text then
            local info = pending_info
            pending_info = nil

            -- widget is the already-constructed InfoMessage instance
            -- (InfoMessage:init() runs synchronously in :new{}, well before
            -- this :show() call). movable[1] = frame, frame[1] = the
            -- HorizontalGroup{icon, span, text} built in infomessage.lua's
            -- own :init(), replaced wholesale below.
            local ok_style, err_style = pcall(function()
                local frame = widget.movable and widget.movable[1]
                if not frame then return end

                -- Make the stock frame an invisible pass-through: our own
                -- card below supplies all the visible chrome, so a second
                -- (differently-shaped) background/border here would show as
                -- a mismatched frame-within-a-frame.
                frame.background = nil
                frame.bordersize = 0
                frame.radius = 0
                frame.padding = 0
                frame[1] = buildOpeningCard(info)

                widget.text = info.byline ~= ""
                    and T(_("Opening %1 %2"), info.title, info.byline)
                    or T(_("Opening %1"), info.title)
            end)
            if not ok_style then
                logger.warn(LOG_PREFIX, "failed to build styled card:", err_style)
            end
        end
        return original_show(self, widget, ...)
    end
end)
if not ok_show then
    logger.warn(LOG_PREFIX, "failed to patch UIManager.show:", err_show)
end

local ok_reader, err_reader = pcall(function()
    local ReaderUI = require("apps/reader/readerui")
    if ReaderUI._original_showReaderCoroutine_openingtitle then return end
    local original_showReaderCoroutine = ReaderUI.showReaderCoroutine
    ReaderUI._original_showReaderCoroutine_openingtitle = original_showReaderCoroutine

    ---@diagnostic disable-next-line: duplicate-set-field
    ReaderUI.showReaderCoroutine = function(self, file, provider, seamless)
        local ok, info = pcall(buildDisplayInfo, file)
        if ok and info then
            pending_info = info
        elseif not ok then
            logger.warn(LOG_PREFIX, "failed to build display info:", info)
        end
        return original_showReaderCoroutine(self, file, provider, seamless)
    end
end)
if not ok_reader then
    logger.warn(LOG_PREFIX, "failed to patch ReaderUI.showReaderCoroutine:", err_reader)
end
