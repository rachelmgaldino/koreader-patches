-- 2-bookshelf-rakuyomi-reparent.lua
--
-- Fixes: after a Rakuyomi reading session (read a chapter, or several,
-- then back all the way out to the library and close it), KOReader lands
-- on a bare, undecorated FileManager instead of Bookshelf -- even with
-- "Start with" set to Bookshelf -- for the rest of the app session.
--
-- Root cause, found via crash (11).log: this is NOT a crash (no Lua error
-- anywhere in the log). It's a widget-stack interaction between core
-- KOReader and how Rakuyomi chains chapters:
--
--   - Rakuyomi opens each chapter as a fresh ReaderUI:showReader() call
--     (auto-advancing to the next chapter re-opens a brand new document,
--     rather than paging within one already-open reader).
--   - Core KOReader's ReaderUI:doShowReader (frontend/apps/reader/
--     readerui.lua, ~line 743) explicitly closes any live FileManager
--     instance before showing the new reader: `FileManager.instance:
--     onClose()`. That's by design (one home context alive at a time),
--     but it closes EVERYTHING parked on that FileManager, including
--     Bookshelf's own overlay widget.
--   - Bookshelf tracks whether its widget is still parked underneath the
--     reader (`_isShowing()`) to decide whether to re-show itself when a
--     book closes -- deliberately, so a user who left Bookshelf for the
--     raw file browser stays there (bookshelf.koplugin's own issue #110).
--     Once its widget gets force-closed mid-Rakuyomi-session (the FIRST
--     chapter-to-chapter transition already does this -- confirmed in the
--     log at the exact moment "close widget: bookshelf" fires, minutes
--     before the user actually left Rakuyomi), that tracking is cleared
--     for good. Every later "close reader -> go home" transition then
--     correctly-by-its-own-logic-but-wrongly-here decides Bookshelf isn't
--     the thing to return to, so the user is stuck on plain FileManager
--     until KOReader restarts.
--
-- Fix: hook Rakuyomi's own LibraryView:onClose -- the one moment that
-- reliably fires when the user actually backs all the way out of Rakuyomi
-- to go home (not on every intermediate chapter transition, which reuses
-- LibraryView without closing it). If "Start with" is Bookshelf and it
-- isn't currently showing, explicitly re-show it. Bookshelf's own show()
-- is idempotent (it no-ops harmlessly if already parked -- see its own
-- _takeOver/_raiseInPlace comments), so this can't cause a double-show.
--
-- Same package.path-injection + retry technique every 2-rakuyomi-*.lua
-- patch in this project uses, since rakuyomi.koplugin isn't guaranteed to
-- be on package.path yet the first time this runs.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-bookshelf-rakuyomi-reparent.lua

local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")

local LOG_PREFIX = "[bookshelf-rakuyomi-reparent]"

local RakuyomiState = { path_added = false }

local function addRakuyomiToPackagePath()
    if RakuyomiState.path_added then return end
    local plugin_path = "plugins/rakuyomi.koplugin"
    if lfs.attributes(plugin_path, "mode") ~= "directory" then return end
    package.path = plugin_path .. "/?.lua;" .. package.path
    RakuyomiState.path_added = true
end

local function requireRakuyomiModule(name)
    local ok, mod = pcall(require, name)
    if ok and mod then return mod end
    addRakuyomiToPackagePath()
    local ok2, mod2 = pcall(require, name)
    if ok2 and mod2 then return mod2 end
    return nil
end

-- Re-shows Bookshelf if (and only if) the user has it set as their home
-- screen and it isn't currently parked. Deferred one tick past
-- LibraryView:onClose so the widget stack (library_view closing, the
-- FileManager underneath settling) finishes unwinding first -- same
-- reasoning as every other UIManager:nextTick deferral in this project's
-- patches.
local function reshowBookshelfIfNeeded()
    local ok, err = pcall(function()
        if G_reader_settings:readSetting("start_with") ~= "bookshelf" then
            return
        end
        local FileManager = require("apps/filemanager/filemanager")
        local fm = FileManager.instance
        local bookshelf = fm and fm.bookshelf
        if not bookshelf then
            logger.info(LOG_PREFIX, "no live Bookshelf instance on the current FileManager, skipping")
            return
        end
        if bookshelf._isShowing and bookshelf:_isShowing() then
            logger.info(LOG_PREFIX, "Bookshelf is already showing, nothing to do")
            return
        end
        logger.info(LOG_PREFIX, "re-showing Bookshelf after a Rakuyomi session left it un-parked")
        bookshelf:show()
    end)
    if not ok then
        logger.warn(LOG_PREFIX, "reshowBookshelfIfNeeded failed:", err)
    end
end

local function patchLibraryViewClose()
    local LibraryView = requireRakuyomiModule("LibraryView")
    if not LibraryView then return false end
    if LibraryView._bookshelf_reparent_patched then return true end
    LibraryView._bookshelf_reparent_patched = true
    logger.info(LOG_PREFIX, "patching LibraryView.onClose")

    local original = LibraryView.onClose
    ---@diagnostic disable-next-line: duplicate-set-field
    LibraryView.onClose = function(self, no_exit)
        local result = original(self, no_exit)
        if not no_exit then
            UIManager:nextTick(reshowBookshelfIfNeeded)
        end
        return result
    end
    return true
end

if not patchLibraryViewClose() then
    -- rakuyomi.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it) -- retry once, shortly after
    -- startup finishes, same pattern as every other rakuyomi patch here.
    UIManager:scheduleIn(2, function()
        if not patchLibraryViewClose() then
            logger.warn(LOG_PREFIX, "rakuyomi.koplugin LibraryView not found, giving up")
        end
    end)
end
