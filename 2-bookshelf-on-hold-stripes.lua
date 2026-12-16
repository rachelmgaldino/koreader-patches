-- 2-bookshelf-on-hold-stripes.lua
--
-- User patch for the "bookshelf" KOReader plugin: gives on-hold books a
-- diagonal-hatch stripe overlay on the cover artwork, instead of the
-- plugin's built-in full fade (flat white wash, no border, no shadow).
-- The cover keeps its normal border/shadow chrome -- only the artwork
-- itself gets hatched, in the same badge_fg colour used elsewhere.
--
-- Pairs with 2-bookshelf-faded-finished.lua: that patch makes FINISHED
-- books use the plugin's full fade too, which made finished and on-hold
-- books look identical. This patch pulls on-hold books back out to a
-- distinct look (hatched, normal chrome) while finished books keep the
-- full fade (flat, no border/shadow) -- see the "status check" note below
-- for how the two patches avoid stepping on each other.
--
-- Only affects the "fade" / "both" on_hold_display modes (Bookshelf
-- settings -> On-hold display). "none" and "pause" are untouched.
--
-- Covers only: on bookshelf 6.x's spine shelves (decide()'s "spines"
-- surface) on-hold books keep bookshelf's own fade. A narrow spine has no
-- cover art to hatch, so turning its fade off there only took the fade away
-- (leaving the pause mark, if that's on); face-out covers on a spine shelf
-- fade with their spines.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-bookshelf-on-hold-stripes.lua.
--
-- TWEAK: the constants right below control whether this is on at all, the
-- stripe width/period, and how opaque the stripes are over the artwork.

local STRIPE_ENABLED  = true
local STRIPE_WIDTH_PX = 6     -- hatch stripe width in dp; visual period is 2x this
local STRIPE_ALPHA    = 0.35  -- 0..1 opacity of the stripes over the cover art

-- See the matching comment in the other two bookshelf patches: everything
-- here is caught and logged rather than allowed to escape, since this runs
-- during KOReader's own startup/render loop.
local function _installOnHoldStripes()
    local ok, CoverProgress = pcall(require, "lib/bookshelf_cover_progress")
    if not ok or not CoverProgress then
        return false
    end
    local ok1b, SpineWidget = pcall(require, "lib/bookshelf_spine_widget")
    if not ok1b or not SpineWidget then
        return false
    end

    local ok2, err = pcall(function()
        local FrameContainer = require("ui/widget/container/framecontainer")
        local Blitbuffer     = require("ffi/blitbuffer")
        local Screen         = require("device").screen

        local stripe_w = Screen:scaleBySize(STRIPE_WIDTH_PX)

        -- Same "resolve the real status" helper as 2-bookshelf-faded-finished.lua
        -- (decide() resolves book.status internally via a readProgress
        -- fallback for status-less "light" book records, but never writes it
        -- back onto the book table -- book.status may still read nil after
        -- calling decide()). Repo.readProgress is TTL-cached, so the extra
        -- lookup here (only taken when book.status is already nil) is cheap.
        local function _resolveStatus(book)
            if not book then return nil end
            if book.status ~= nil then return book.status end
            if not book.filepath then return nil end
            local ok3, Repo = pcall(require, "lib/bookshelf_book_repository")
            if not ok3 or not Repo then return nil end
            local ok4, _pct, status = pcall(Repo.readProgress, book.filepath)
            if not ok4 then return nil end
            return status
        end

        -- 1. decide(): repurpose on_hold_fade into a new on_hold_stripe
        --    signal, but ONLY for on-hold/abandoned books. 2-bookshelf-
        --    faded-finished.lua also sets on_hold_fade = true, for FINISHED
        --    books -- without checking status here we'd wrongly convert
        --    those into stripes too, regardless of which patch loads first.
        --    Bookshelf 6.x calls decide(book, surface), where surface is
        --    "spines" on a spine shelf and anything else means covers. Every
        --    argument is passed on untouched, so each surface keeps its own
        --    mark switches, and "spines" is left alone (see the header).
        local original_decide = CoverProgress.decide
        ---@diagnostic disable-next-line: duplicate-set-field
        CoverProgress.decide = function(book, surface, ...)
            local result = original_decide(book, surface, ...)
            if STRIPE_ENABLED and surface ~= "spines" and result and result.on_hold_fade then
                local status = _resolveStatus(book)
                if status == "on_hold" or status == "abandoned" then
                    -- False so the stock renderer keeps normal border/shadow
                    -- (both _renderShadowedCard's shadow-skip and
                    -- _wrapCoverInCard's white-border/lightenRect treatment
                    -- key off this same field) -- our own on_hold_stripe
                    -- flag carries the "hatch the cover" signal instead.
                    result.on_hold_fade   = false
                    result.on_hold_stripe = true
                end
            end
            return result
        end

        -- 2. _wrapCoverInCard: wrap the plain cover image in a hatched
        --    FrameContainer BEFORE handing it to the original method, so
        --    the plugin's own (private, unreachable) corner-rounding logic
        --    treats our hatch exactly like it would the plain image --
        --    rounds its corners and paints the border same as always, no
        --    need to duplicate any of that here.
        local original_wrap = SpineWidget._wrapCoverInCard
        ---@diagnostic disable-next-line: duplicate-set-field
        SpineWidget._wrapCoverInCard = function(self, cover_inner, card_w, card_h, border)
            local ok5, wants_stripe = pcall(function()
                return self.show_progress
                    and not self.is_selected and not self.is_bulk_selected
                    and CoverProgress.decide(self.book, self.marks_surface).on_hold_stripe
            end)
            if ok5 and wants_stripe then
                local ok6, colors = pcall(CoverProgress.resolvedColors)
                local stripe_color = (ok6 and colors and colors.badge_fg) or Blitbuffer.COLOR_BLACK
                local ok7, striped = pcall(function()
                    return FrameContainer:new{
                        bordersize        = 0,
                        padding           = 0,
                        margin            = 0,
                        stripe_width      = stripe_w,
                        stripe_color      = stripe_color,
                        stripe_over       = true,
                        stripe_over_alpha = STRIPE_ALPHA,
                        cover_inner,
                    }
                end)
                if ok7 and striped then
                    cover_inner = striped
                end
            end
            return original_wrap(self, cover_inner, card_w, card_h, border)
        end
    end)

    if not ok2 then
        require("logger").warn("[bookshelf-patch] on-hold stripes: install failed:", err)
        return false
    end
    return true
end

if not _installOnHoldStripes() then
    -- bookshelf.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it) -- retry once, shortly after
    -- startup finishes, instead of silently never patching.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not _installOnHoldStripes() then
            require("logger").warn("[bookshelf-patch] on-hold stripes: bookshelf.koplugin not found, skipping")
        end
    end)
end
