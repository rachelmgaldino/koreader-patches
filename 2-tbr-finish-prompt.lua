-- 2-tbr-finish-prompt.lua
--
-- User patch: when you reach the end of a book (KOReader's own "EndOfBook"
-- event -- the same one that drives KOReader's native end-of-document
-- dialog, and that KOAssistant's own "suggest next read" popup taps into),
-- and that book is currently in your TBR collection, asks whether to
-- remove it from TBR.
--
-- Deliberately independent of the bookshelf plugin: this only touches core
-- KOReader (ReaderStatus, ReadCollection), so it keeps working even if you
-- ever stop using bookshelf.koplugin for browsing. See
-- 2-bookshelf-add-to-tbr.lua for the bookshelf-specific button/badge half
-- of the TBR feature -- the two files intentionally share no code or
-- state, just the same TARGET_COLLECTION_NAME value by convention.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-tbr-finish-prompt.lua
-- (the "2-" prefix runs it once KOReader's UI is up -- see KOReader's
-- "User patches" wiki page for details on the numbering).

-- Name of your TBR collection. Must match the constant of the same name in
-- 2-bookshelf-add-to-tbr.lua (case-sensitive) -- edit both if you rename it.
local TARGET_COLLECTION_NAME = "To Be Read"

-- Popup icon: "tag-remove" (Nerd Font / Material Design Icons), picked via
-- the Icon Browser plugin.
local REMOVE_PROMPT_GLYPH = "\u{EE21}"

-- Core frontend file, always on package.path once KOReader's UI is up (no
-- plugin-load race like bookshelf.koplugin has), so no retry-on-schedule
-- fallback is needed here.
local ok, ReaderStatus = pcall(require, "apps/reader/modules/readerstatus")
if not ok or not ReaderStatus then
    require("logger").warn("[tbr-patch] finish-prompt: apps/reader/modules/readerstatus not found, skipping")
    return
end

local ok2, err = pcall(function()
    local UIManager  = require("ui/uimanager")
    local ConfirmBox = require("ui/widget/confirmbox")
    local logger     = require("logger")
    local _          = require("gettext")

    local original_end_of_book = ReaderStatus.onEndOfBook

    ---@diagnostic disable-next-line: duplicate-set-field
    ReaderStatus.onEndOfBook = function(self)
        local result = original_end_of_book(self)

        local ok3, err3 = pcall(function()
            local fp = self.document and self.document.file
            if not fp then return end

            local rc_ok, rc = pcall(require, "readcollection")
            local coll = rc_ok and rc and rc.coll and rc.coll[TARGET_COLLECTION_NAME]
            if not (coll and coll[fp] ~= nil) then
                return
            end

            -- Delay so this shows up AFTER KOReader's own end-of-document
            -- dialog / BookStatusWidget, instead of fighting it for the
            -- same paint -- same 0.3s KOAssistant uses for its own
            -- end-of-book popup, for the same reason.
            UIManager:scheduleIn(0.3, function()
                local dialog = ConfirmBox:new{
                    text = _("Remove this book from To Be Read?"),
                    ok_text = _("Remove"),
                    cancel_text = _("Keep"),
                    ok_callback = function()
                        local rc2_ok, rc2 = pcall(require, "readcollection")
                        if rc2_ok and rc2 then
                            pcall(function() rc2:removeItem(fp, TARGET_COLLECTION_NAME) end)
                            pcall(function() rc2:write() end)
                        end
                    end,
                }
                -- Swap the default "notice-question" icon for a Nerd Font
                -- glyph (tag-remove): ConfirmBox's `icon` field only
                -- resolves bundled/user SVG-PNG files (ui/widget/iconwidget.lua),
                -- not Nerd Font codepoints, so there's no icon name we could
                -- just pass in. Reaches into this ONE already-built dialog's
                -- widget tree instead of monkeypatching the shared ConfirmBox
                -- class every confirm dialog in KOReader uses -- content[1]
                -- is the icon slot inside ConfirmBox:init()'s
                -- `HorizontalGroup:new{ IconWidget:new{...}, HorizontalSpan, text_group }`.
                pcall(function()
                    -- dialog.movable[1] = frame (FrameContainer), frame[1] =
                    -- the VerticalGroup wrapping content+spacer+button_table,
                    -- and that VerticalGroup's [1] = content itself -- three
                    -- levels down from .movable, not two.
                    local content = dialog.movable and dialog.movable[1]
                        and dialog.movable[1][1] and dialog.movable[1][1][1]
                    local old_icon = content and content[1]
                    if not old_icon then return end
                    local icon_dims = old_icon:getSize()
                    local TextWidget = require("ui/widget/textwidget")
                    local Font = require("ui/font")
                    local Blitbuffer = require("ffi/blitbuffer")
                    local Geom = require("ui/geometry")
                    local OverlapGroup = require("ui/widget/overlapgroup")
                    -- Sized well below icon_dims.h -- Nerd Font glyphs
                    -- measure taller than their nominal font size (ascent/
                    -- descent overhead) to begin with, and this is smaller
                    -- again on top of that per the user's request.
                    local glyph = TextWidget:new{
                        text = REMOVE_PROMPT_GLYPH,
                        face = Font:getFace("symbols", math.floor(icon_dims.h * 0.60)),
                        fgcolor = Blitbuffer.COLOR_BLACK,
                    }
                    -- content's HorizontalGroup uses align = "center", which
                    -- centers the glyph's MEASURED box -- but that box
                    -- includes ascent/descent whitespace that sits low
                    -- relative to the visible ink (same issue the Icon
                    -- Browser's favorite-star badge had), so a naive centered
                    -- box still reads as sitting low. Wrap it in a fixed
                    -- dimen matching the ORIGINAL icon's footprint (so the
                    -- row's own layout/height is unaffected) and position the
                    -- glyph inside via overlap_offset -- plain centered, no
                    -- manual nudge (removed to test whether the smaller 0.60
                    -- size alone reads as centered without one).
                    local glyph_dims = glyph:getSize()
                    glyph.overlap_offset = {
                        math.floor((icon_dims.w - glyph_dims.w) / 2),
                        math.floor((icon_dims.h - glyph_dims.h) / 2),
                    }
                    content[1] = OverlapGroup:new{
                        dimen = Geom:new{ w = icon_dims.w, h = icon_dims.h },
                        glyph,
                    }
                end)
                UIManager:show(dialog)
            end)
        end)

        if not ok3 then
            logger.warn("[tbr-patch] finish-prompt: failed to show/handle prompt:", err3)
        end

        return result
    end
end)

if not ok2 then
    require("logger").warn("[tbr-patch] finish-prompt: install failed:", err)
end
