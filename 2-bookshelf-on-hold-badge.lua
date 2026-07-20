-- 2-bookshelf-on-hold-patch.lua
--
-- User patch for the "bookshelf" KOReader plugin: replaces the on-hold
-- badge's pause-circle icon with an "on hold" text pill, in the same spot,
-- same colours (badge_bg fill / badge_fg border+text) as the stock badge.
-- The "fade cover" and "badge" on-hold display options (on_hold_display:
-- pause / fade / both) are untouched -- this only changes what the badge
-- itself looks like.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-bookshelf-onhold-label-badge.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).
--
-- TWEAK: edit the constants right below to change the label text, its
-- size relative to the badge, or its padding/corner rounding.

local LABEL_TEXT        = "on hold"
local LABEL_FONT_FACE   = "cfont"
local LABEL_BOLD        = false -- true = heavier/blockier text, false = regular weight
local LABEL_FONT_SCALE  = 0.24  -- font height as a fraction of the badge "diameter"
local LABEL_MIN_FONT_PX = 7     -- floor for the auto-shrink-to-fit loop below, in dp
local LABEL_PAD_H_SCALE = 0.22  -- left/right padding as a fraction of the badge "diameter"
local LABEL_PAD_V_SCALE = 0.14  -- top/bottom padding as a fraction of the badge "diameter"
-- No radius constant: the corners are always rounded to a full pill/stadium
-- shape (radius = half the pill's own height), computed below once the
-- label size is known.

-- Everything that can go wrong here (a bad require, a bad face name, a nil
-- somewhere) is caught and logged instead of allowed to escape -- this runs
-- during KOReader's own startup/render loop, where an uncaught error can
-- take the whole app down rather than just this cosmetic tweak.
local function _installOnHoldLabelBadge()
    local ok, CoverProgress = pcall(require, "lib/bookshelf_cover_progress")
    if not ok or not CoverProgress then
        return false
    end

    local ok2, err = pcall(function()
        local FrameContainer = require("ui/widget/container/framecontainer")
        local TextWidget      = require("ui/widget/textwidget")
        local Font            = require("ui/font")
        local Size            = require("ui/size")
        local Screen          = require("device").screen

        local min_font_px = Screen:scaleBySize(LABEL_MIN_FONT_PX)

        -- Bookshelf calls this with diameter = card_w * 0.30 (see the
        -- on-hold badge section of bookshelf_spine_widget.lua) -- back
        -- that out so we can keep the label from overflowing narrow grid
        -- thumbnails.
        local function _cardWidthFromDiameter(diameter)
            return diameter / 0.30
        end

        local original_build = CoverProgress.buildPauseBadgeWidget

        -- Replaces CoverProgress.buildPauseBadgeWidget (the drawn
        -- pause-circle "button"). bookshelf_spine_widget.lua looks this
        -- function up on the module table fresh at every render, so
        -- overwriting the field here is enough -- no need to touch the
        -- call site.
        ---@diagnostic disable-next-line: duplicate-set-field
        CoverProgress.buildPauseBadgeWidget = function(diameter, fill, fg, border)
            local ok3, widget_or_err = pcall(function()
                local function buildLabel(font_px)
                    return TextWidget:new{
                        text    = LABEL_TEXT,
                        face    = Font:getFace(LABEL_FONT_FACE, font_px),
                        bold    = LABEL_BOLD,
                        fgcolor = fg,
                    }
                end

                local font_px = math.max(min_font_px, math.floor(diameter * LABEL_FONT_SCALE))
                local max_label_w = math.floor(_cardWidthFromDiameter(diameter) * 0.82)

                local label = buildLabel(font_px)
                while label:getSize().w > max_label_w and font_px > min_font_px do
                    label:free()
                    font_px = math.max(min_font_px, font_px - 1)
                    label = buildLabel(font_px)
                end

                local pad_h = math.max(Size.padding.small, math.floor(diameter * LABEL_PAD_H_SCALE))
                local pad_v = math.max(math.floor(Size.padding.small / 2), math.floor(diameter * LABEL_PAD_V_SCALE))
                local bw    = border or Size.border.thin
                -- Full stadium/pill: radius = half the pill's own outer
                -- height, so the left/right ends are perfect semicircles
                -- no matter what font size or padding this ends up with.
                local radius = math.floor((label:getSize().h + 2 * pad_v + 2 * bw) / 2)

                return FrameContainer:new{
                    background     = fill,
                    bordersize     = bw,
                    color          = fg,
                    radius         = radius,
                    margin         = 0,
                    padding_left   = pad_h,
                    padding_right  = pad_h,
                    padding_top    = pad_v,
                    padding_bottom = pad_v,
                    label,
                }
            end)

            if ok3 then
                return widget_or_err
            end
            require("logger").warn("[bookshelf-patch] on-hold label badge render failed, falling back to stock badge:", widget_or_err)
            return original_build(diameter, fill, fg, border)
        end
    end)

    if not ok2 then
        require("logger").warn("[bookshelf-patch] on-hold label badge: install failed:", err)
        return false
    end
    return true
end

if not _installOnHoldLabelBadge() then
    -- bookshelf.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it) -- retry once, shortly after
    -- startup finishes, instead of silently never patching.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not _installOnHoldLabelBadge() then
            require("logger").warn("[bookshelf-patch] on-hold label badge: bookshelf.koplugin not found, skipping")
        end
    end)
end
