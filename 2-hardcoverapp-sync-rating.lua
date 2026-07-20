-- 2-hardcoverapp-sync-rating.lua
--
-- User patch: syncs a book's star rating to Hardcover the moment it's set,
-- from either of two rating UIs -- KOReader core's own end-of-book screen
-- (BookStatusWidget) and bookshelf's own rating mechanism
-- (BookshelfWidget:_setBookRating). Also suppresses hardcoverapp's own
-- separate "Hardcover status saved" notification (shown when it auto-marks
-- a book Finished), so finishing a book only shows the ONE notification --
-- "Hardcover updated" -- that fires when the end-of-book screen actually
-- closes, instead of two separate popups for the same event.
--
-- What's already working, untouched by this patch: hardcoverapp's own
-- automatic status sync. When you finish a book with the "pop-up" end-of-
-- document action (the default), hardcoverapp's onEndOfBook waits 30
-- seconds, then re-reads the document's sidecar `summary.status` and marks
-- the book Finished on Hardcover if it's "complete". That's the confirmed-
-- working mechanism behind "KOReader marks it read on Hardcover for me."
--
-- What's missing: BookStatusWidget (frontend/ui/widget/bookstatuswidget.lua)
-- stores your star rating in that exact same sidecar table, right next to
-- status -- self.summary.rating, flushed to disk in :onClose() (see the
-- schema comment at the top of that file). hardcoverapp's 30-second-later
-- check only ever looks at summary.status; summary.rating is never read by
-- anything, so a rating set there just sits in the sidecar file and never
-- reaches Hardcover -- hence the "have to open the Hardcover app or its
-- KOReader settings menu manually" workaround.
--
-- Note this is a DIFFERENT thing from the "Confirm changes to book read
-- status" setting in hardcoverapp's own menu -- that only guards its own
-- manual "Mark as Reading/Finished/DNF" buttons (hardcover_menu.lua), not
-- any automatic sync path, which is why it never prompted before
-- auto-marking a book read.
--
-- Both hooks push through the SAME lookup (pushRatingToHardcover /
-- getLinkedBookId below) -- NOT the live HardcoverApp instance's own
-- settings/state. First version of this patch used `app.settings:
-- bookLinked()` / `app.state.book_status` (the live ReaderUI-scoped
-- hardcoverapp instance's own in-memory snapshot) for the BookStatusWidget
-- hook, and it wrongly reported a confirmed-linked book as "not linked" --
-- confirmed by testing: the SAME book, same session, was found immediately
-- (with a real Hardcover user_book id) via bookshelf's own
-- lib/bookshelf_hardcover link lookup, which checks bookshelf's own internal
-- link table FIRST and only falls back to hardcoverapp's mirrored settings
-- copy. The mirror between the two isn't always in sync (bookshelf_hardcover
-- .lua's own comments note it deliberately skips notifying the live
-- HardcoverApp instance of link changes, to dodge a separate crash), so
-- trusting the live instance's snapshot was the bug.
--
-- getLinkedBookId() therefore tries bookshelf's lookup first (when
-- bookshelf is installed), then falls back to a FRESH read of hardcoverapp's
-- own settings file straight off disk -- not through any cached live
-- instance -- so the core end-of-book hook (which has nothing to do with
-- bookshelf conceptually) still works correctly if bookshelf is ever
-- disabled or absent. No hard dependency on bookshelf either way.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-hardcoverapp-sync-rating.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")
local _ = require("gettext")

local LOG_PREFIX = "[hardcoverapp-patch] sync-rating:"

-- Resolves a document's Hardcover book_id. Tries bookshelf's own lookup
-- first when bookshelf is installed (it checks bookshelf's own link table,
-- which testing showed can be ahead of hardcoverapp's mirrored copy of it).
-- Falls back to a FRESH read of hardcoverapp's own settings file directly --
-- not through any cached live HardcoverApp instance, which is what caused
-- the original staleness bug -- so this works even without bookshelf
-- installed at all, no hard dependency on it.
local function getLinkedBookId(filepath)
    local ok_bh, BookshelfHardcover = pcall(require, "lib/bookshelf_hardcover")
    if ok_bh and BookshelfHardcover then
        local link = BookshelfHardcover.getLink(filepath)
        if link and link.book_id then
            return link.book_id, "bookshelf link table"
        end
    end

    local ok_ls, LuaSettings = pcall(require, "luasettings")
    local ok_ds, DataStorage = pcall(require, "datastorage")
    if not (ok_ls and ok_ds) then return nil end
    local path = DataStorage:getSettingsDir() .. "/hardcoversync_settings.lua"
    local ok_open, settings = pcall(function() return LuaSettings:open(path) end)
    if not (ok_open and settings) then return nil end
    local books = settings:readSetting("books")
    local entry = books and books[filepath]
    if entry and entry.book_id then
        return entry.book_id, "hardcoverapp settings (fresh read)"
    end
    return nil
end

-- The one real lookup+push, shared by both hooks. filepath/rating are all it
-- needs -- no live HardcoverApp instance required.
local function pushRatingToHardcover(filepath, rating, source)
    local ok, err = pcall(function()
        logger.info(LOG_PREFIX, source, "fired, filepath =", filepath, "rating =", rating)
        if not filepath then return end
        if rating == nil then
            logger.info(LOG_PREFIX, "skip: rating cleared (nil) -- not pushed")
            return
        end

        local book_id, link_source = getLinkedBookId(filepath)
        if not book_id then
            logger.info(LOG_PREFIX, "skip: book not linked to Hardcover (checked bookshelf + hardcoverapp settings)")
            return
        end
        logger.info(LOG_PREFIX, "resolved book_id =", book_id, "via", link_source)

        local ok_api, Api = pcall(require, "hardcover/lib/hardcover_api")
        local ok_user, User = pcall(require, "hardcover/lib/user")
        if not (ok_api and Api and ok_user and User) then
            logger.info(LOG_PREFIX, "skip: hardcoverapp API modules not available")
            return
        end

        local ok_uid, user_id = pcall(User.getId, User)
        if not ok_uid or not user_id then
            logger.info(LOG_PREFIX, "skip: could not fetch Hardcover user id")
            return
        end

        local ok_ub, user_book = pcall(Api.findUserBook, Api, book_id, user_id)
        if not ok_ub or not user_book or not user_book.id then
            logger.info(LOG_PREFIX, "skip: no Hardcover user_book record for this book yet")
            return
        end
        logger.info(LOG_PREFIX, "user_book.id =", user_book.id, "user_book.rating =", user_book.rating,
            "new rating =", rating)
        if user_book.rating == rating then
            logger.info(LOG_PREFIX, "skip: rating already matches Hardcover's cached value")
            return
        end

        logger.info(LOG_PREFIX, "calling Api:updateRating", user_book.id, rating)
        local function push()
            local result = Api:updateRating(user_book.id, rating)
            if result then
                local Notification = require("ui/widget/notification")
                require("ui/uimanager"):show(Notification:new { text = _("Hardcover updated") })
                logger.info(LOG_PREFIX, "rating", rating, "synced (" .. source .. ")")
            else
                logger.warn(LOG_PREFIX, "Api:updateRating returned no result (nil/false)")
            end
        end
        local ok_net, NetworkMgr = pcall(require, "ui/network/manager")
        if ok_net and NetworkMgr and type(NetworkMgr.runWhenOnline) == "function" then
            NetworkMgr:runWhenOnline(push)
        else
            push()
        end
    end)
    if not ok then
        logger.warn(LOG_PREFIX, source, "hook failed:", err)
    end
end

-- Core end-of-book screen: BookStatusWidget:onClose() is the exact moment
-- the rating is finalized -- same moment KOReader itself flushes
-- self.summary to the sidecar.
local function installCorePatch()
    local ok, BookStatusWidget = pcall(require, "ui/widget/bookstatuswidget")
    if not ok or not BookStatusWidget then return false end
    if BookStatusWidget._sync_rating_patched then return true end
    BookStatusWidget._sync_rating_patched = true
    logger.info(LOG_PREFIX, "patching BookStatusWidget.onClose")

    local original = BookStatusWidget.onClose
    ---@diagnostic disable-next-line: duplicate-set-field
    BookStatusWidget.onClose = function(self, ...)
        -- Capture everything we need BEFORE calling the real onClose, not
        -- after. The real onClose's LAST action is calling self.close_callback
        -- (when one was passed -- e.g. the "book_status_file_browser" end-of-
        -- document action wires one up that calls ReaderStatus:openFileBrowser,
        -- which does self.ui:onClose() -- tearing down the whole ReaderUI
        -- SYNCHRONOUSLY, before this wrapper gets control back). Reading
        -- self.ui.document.file afterward would be reaching into an already-
        -- torn-down ReaderUI and silently finding nothing.
        local ok0, filepath, rating, updated = pcall(function()
            return self.ui and self.ui.document and self.ui.document.file,
                self.summary and self.summary.rating,
                self.updated
        end)
        if not ok0 then
            logger.warn(LOG_PREFIX, "failed to read BookStatusWidget state before close:", filepath)
            filepath, rating, updated = nil, nil, nil
        end
        logger.info(LOG_PREFIX, "BookStatusWidget.onClose firing: filepath =", filepath,
            "rating =", rating, "updated =", updated)

        local ok2, result = pcall(original, self, ...)
        if not ok2 then
            logger.warn(LOG_PREFIX, "original BookStatusWidget.onClose errored:", result)
        end

        local ok3, err3 = pcall(function()
            if not updated then
                logger.info(LOG_PREFIX, "skip: self.updated was false")
                return
            end
            if rating == nil then
                logger.info(LOG_PREFIX, "skip: summary.rating was nil")
                return
            end
            if not filepath then
                logger.info(LOG_PREFIX, "skip: no document filepath captured")
                return
            end
            pushRatingToHardcover(filepath, rating, "core end-of-book screen")
        end)
        if not ok3 then
            logger.warn(LOG_PREFIX, "core onClose hook failed:", err3)
        end

        return result
    end
    return true
end

-- Bookshelf's own rating path: BookshelfWidget:_setBookRating(book,
-- new_rating, opts) is the single choke point for every rating change made
-- through bookshelf (cover-tap, the Edit tab's stars, bulk actions).
local function installBookshelfPatch()
    local ok, BookshelfWidget = pcall(require, "lib/bookshelf_widget")
    if not ok or not BookshelfWidget then return false end
    if BookshelfWidget._sync_rating_patched then return true end
    BookshelfWidget._sync_rating_patched = true
    logger.info(LOG_PREFIX, "patching BookshelfWidget._setBookRating")

    local original = BookshelfWidget._setBookRating
    ---@diagnostic disable-next-line: duplicate-set-field
    BookshelfWidget._setBookRating = function(self, book, new_rating, opts)
        local result = original(self, book, new_rating, opts)
        pushRatingToHardcover(book and book.filepath, new_rating, "bookshelf")
        return result
    end
    return true
end

-- Suppresses hardcoverapp's OWN "Hardcover status saved" notification
-- (main.lua's onEndOfBook, shown right when it auto-marks the book
-- Finished) so only our "Hardcover updated" one shows -- the one that
-- pops when the end-of-book screen actually closes, which is the more
-- useful of the two since it confirms the moment you're actually done with
-- the book. Filters UIManager:show by exact widget.text match rather than
-- patching HardcoverApp.onEndOfBook itself: that function's real work
-- (marking the book Finished) still needs to run untouched, only the
-- notification is unwanted, and the notification is constructed deep inside
-- an async self.wifi:withWifi(...) callback -- reachable this way, not by
-- temporarily swapping a constructor around the synchronous call the way
-- other patches in this project do (that trick needs the whole thing to
-- happen before the override gets restored; this doesn't).
-- "Hardcover status saved" is a hardcoded, hardcoverapp-specific string
-- that appears in exactly one LIVE code path in the whole install (the
-- other, onDocSettingsItemsChanged, is dead -- nothing ever fires that
-- event in this KOReader version), so an exact-text filter here is safe:
-- it can't catch any unrelated message.
local function installSuppressStatusNotification()
    local ok, UIManager = pcall(require, "ui/uimanager")
    if not ok or not UIManager then return false end
    if UIManager._sync_rating_suppress_patched then return true end
    UIManager._sync_rating_suppress_patched = true
    logger.info(LOG_PREFIX, "patching UIManager.show (suppress duplicate status notification)")

    local SUPPRESS_TEXT = _("Hardcover status saved")
    local original_show = UIManager.show
    ---@diagnostic disable-next-line: duplicate-set-field
    UIManager.show = function(self, widget, ...)
        if type(widget) == "table" and widget.text == SUPPRESS_TEXT then
            logger.info(LOG_PREFIX, "suppressed duplicate 'Hardcover status saved' notification")
            return
        end
        return original_show(self, widget, ...)
    end
    return true
end

if not installCorePatch() then
    logger.warn(LOG_PREFIX, "could not patch BookStatusWidget; core rating sync not applied")
end

if not installSuppressStatusNotification() then
    logger.warn(LOG_PREFIX, "could not patch UIManager.show; duplicate status notification not suppressed")
end

if not installBookshelfPatch() then
    -- bookshelf.koplugin wasn't on package.path yet (this patch ran before
    -- KOReader's plugin loader got to it) -- retry once, shortly after
    -- startup finishes, same pattern as the other bookshelf patches.
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not installBookshelfPatch() then
            logger.warn(LOG_PREFIX, "bookshelf.koplugin not found, bookshelf rating sync not applied")
        end
    end)
end
