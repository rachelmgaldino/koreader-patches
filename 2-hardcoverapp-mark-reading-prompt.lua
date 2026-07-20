-- 2-hardcoverapp-mark-reading-prompt.lua
--
-- User patch for the "Hardcover" KOReader plugin (hardcoverapp.koplugin):
-- after you've read a few pages (10 by default, adjustable) of a book,
-- checks whether it's linked to Hardcover and, if so, whether it's marked
-- "Currently Reading" there -- then asks accordingly:
--   * Linked, not reading yet -> "Mark as Currently Reading?"
--   * Not linked at all (autolink missed it, or is off) -> "Link to
--     Hardcover and mark as Currently Reading?" -- opens hardcoverapp's own
--     Link Book search dialog, then marks it reading once you've picked one.
-- So books don't sit unlinked or as "Want to Read" just because autolink
-- didn't catch it or you forgot to flip the status yourself.
--
-- No extra network cost: hardcoverapp already fetches the linked book's
-- current status into self.state.book_status on every open (that's how it
-- decides whether to sync your page progress) -- this patch only reads that
-- already-fetched value, it doesn't add its own status check.
--
-- The "turn off after marking" half of the idea needs no bookkeeping either:
-- Cache:updateBookStatus (the same call hardcoverapp's own "Mark as Reading"
-- menu button uses) updates self.state.book_status immediately, so the
-- condition (status ~= READING) is simply false for the rest of this session,
-- and the next real open re-fetches the genuinely-updated status from
-- Hardcover itself. No flag to remember and no flag to clear.
--
-- Three things added beyond the original idea, all in hardcoverapp's own
-- Settings submenu:
--   1. A per-book "Don't ask for this book" dismiss option (stored via
--      hardcoverapp's own per-book settings, same mechanism it already uses
--      for linking) -- for books you deliberately don't want tracked, so
--      saying no doesn't mean getting asked again on every single open.
--   2. A global on/off toggle, so the whole feature can be switched off
--      without touching this file.
--   3. A "Pages before asking" spinner (1-200, default 10) to change the
--      page-count threshold, same SpinWidget UI hardcoverapp's own "Track
--      frequency" setting uses.
--
-- Implementation note: hardcoverapp's own internal modules (Cache, the
-- STATUS enum, etc.) live under bare require names that only resolve once
-- the plugin's own directory is on package.path, and that addition doesn't
-- persist past KOReader's own plugin-loading pass (see pluginloader.lua's
-- own package.path save/restore). Rather than re-adding it, this patch never
-- requires anything from inside hardcoverapp.koplugin at all -- it reaches
-- the plugin purely through the live instances every ReaderUI already
-- exposes (self.hardcoverapp, and its own .cache/.settings/.state/.menu
-- fields), and calls methods on them exactly like hardcoverapp's own code
-- does. STATUS.READING's value (2) is hardcoded below, copied from
-- hardcoverapp.koplugin/hardcover/lib/constants/hardcover.lua -- it's a
-- stable public API constant, not an implementation detail.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-hardcoverapp-mark-reading-prompt.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local LOG_PREFIX = "[hardcoverapp-patch] mark-reading-prompt:"

local PAGES_BEFORE_PROMPT_DEFAULT = 10
local STATUS_READING = 2 -- HARDCOVER.STATUS.READING, see header note
local ASK_SETTING_KEY = "patch_ask_mark_reading_prompt" -- global on/off, default on
local PAGES_SETTING_KEY = "patch_reading_prompt_pages" -- page threshold, default 10
local DISMISS_BOOK_KEY = "patch_reading_prompt_dismissed" -- per-book "don't ask"

local function askEnabled(app)
    return app.settings:readSetting(ASK_SETTING_KEY) ~= false
end

local function pageThreshold(app)
    local v = app.settings:readSetting(PAGES_SETTING_KEY)
    return (type(v) == "number" and v > 0) and v or PAGES_BEFORE_PROMPT_DEFAULT
end

local function bookDismissed(app, file)
    return app.settings:readBookSetting(file, DISMISS_BOOK_KEY) == true
end

local function bookTitle(app, file)
    local doc_props = app.ui and app.ui.doc_props
    if doc_props and doc_props.title and doc_props.title ~= "" then
        return doc_props.title
    end
    return file and file:match("([^/\\]+)$") or _("this book")
end

local function showPrompt(app)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local Notification = require("ui/widget/notification")

    local file = app.ui.document.file
    local title = bookTitle(app, file)

    local dialog
    dialog = ButtonDialog:new {
        title = T(_("Mark \"%1\" as Currently Reading on Hardcover?"), title),
        buttons = {
            {
                {
                    text = _("Yes"),
                    callback = function()
                        UIManager:close(dialog)
                        app.wifi:withWifi(function()
                            app.cache:updateBookStatus(file, STATUS_READING)
                            UIManager:show(Notification:new {
                                text = _("Marked as Currently Reading"),
                            })
                        end)
                    end,
                },
            },
            {
                {
                    text = _("Not now"),
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Don't ask for this book"),
                    callback = function()
                        UIManager:close(dialog)
                        app.settings:updateBookSetting(file, { [DISMISS_BOOK_KEY] = true })
                    end,
                },
            },
        },
    }
    logger.info(LOG_PREFIX, "about to UIManager:show mark-as-reading dialog")
    UIManager:show(dialog)
    logger.info(LOG_PREFIX, "UIManager:show returned for mark-as-reading dialog")
end

-- Not-linked-yet variant: opens hardcoverapp's own Link Book search dialog
-- (the exact same call its "Link book" menu item makes -- Hardcover:linkBook
-- saves book_id/edition_id into this document's settings BEFORE the
-- callback fires, so updateBookStatus below can rely on them being there
-- already), then marks the newly-linked book as reading.
local function showLinkPrompt(app)
    local ButtonDialog = require("ui/widget/buttondialog")
    local UIManager = require("ui/uimanager")
    local Notification = require("ui/widget/notification")

    local file = app.ui.document.file
    local title = bookTitle(app, file)

    local dialog
    dialog = ButtonDialog:new {
        title = T(_("Link \"%1\" to Hardcover and mark as Currently Reading?"), title),
        buttons = {
            {
                {
                    text = _("Yes"),
                    callback = function()
                        UIManager:close(dialog)
                        app.hardcover:showLinkBookDialog(false, function(_book)
                            app.wifi:withWifi(function()
                                app.cache:updateBookStatus(file, STATUS_READING)
                                UIManager:show(Notification:new {
                                    text = _("Linked and marked as Currently Reading"),
                                })
                            end)
                        end)
                    end,
                },
            },
            {
                {
                    text = _("Not now"),
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Don't ask for this book"),
                    callback = function()
                        UIManager:close(dialog)
                        app.settings:updateBookSetting(file, { [DISMISS_BOOK_KEY] = true })
                    end,
                },
            },
        },
    }
    logger.info(LOG_PREFIX, "about to UIManager:show link+mark dialog")
    UIManager:show(dialog)
    logger.info(LOG_PREFIX, "UIManager:show returned for link+mark dialog")
end

local function maybePrompt(app)
    if not (app.enabled and app.ui and app.ui.document) then
        logger.info(LOG_PREFIX, "skip: app disabled or no document")
        return
    end
    if not askEnabled(app) then
        logger.info(LOG_PREFIX, "skip: ask-to-mark setting is off")
        return
    end

    local file = app.ui.document.file
    if bookDismissed(app, file) then
        logger.info(LOG_PREFIX, "skip: dismissed for this book")
        return
    end

    -- bookLinked() (book_id saved locally) is the precise "is this linked"
    -- check -- distinct from state.book_status.id, which only populates once
    -- the async Hardcover fetch completes and can lag a few seconds behind.
    if not app.settings:bookLinked() then
        logger.info(LOG_PREFIX, "not linked, scheduling link+mark prompt")
        require("ui/uimanager"):nextTick(function() showLinkPrompt(app) end)
        return
    end

    local status = app.state.book_status
    if status and status.status_id == STATUS_READING then
        logger.info(LOG_PREFIX, "skip: already marked Currently Reading")
        return
    end

    -- Shown via nextTick rather than directly here: onPageUpdate/onPosUpdate
    -- fire from inside hardcoverapp's own debounced callback / core event
    -- dispatch, and showing a brand-new top-level dialog synchronously from
    -- inside that call stack was reaching UIManager:show() (per the log)
    -- without ever becoming visible on screen -- deferring to the next tick
    -- lets that call stack unwind first, same pattern used elsewhere in this
    -- codebase (e.g. rakuyomi's own UpdateChecker) for showing a dialog from
    -- an unusual context.
    logger.info(LOG_PREFIX, "linked but not reading, scheduling mark-as-reading prompt")
    require("ui/uimanager"):nextTick(function() showPrompt(app) end)
end

-- Shared page-seen bookkeeping, called from both event hooks below (reader
-- rolling.lua's reflowable documents fire "PosUpdate"; paging.lua's
-- fixed-layout documents -- PDF, CBZ, DjVu, images -- only ever fire
-- "PageUpdate", never "PosUpdate". Hooking just one misses half of all
-- document types entirely. De-duped on page number, so if a document
-- happens to fire both events for the same page, it still only counts once.
local function handlePageSeen(self, page, source)
    local ok, err = pcall(function()
        if self._reading_prompt_shown then return end
        if page == nil or page == self._reading_prompt_last_page then return end
        self._reading_prompt_last_page = page
        self._reading_prompt_pages_seen = (self._reading_prompt_pages_seen or 0) + 1
        logger.info(LOG_PREFIX, source, ": page", page, "count", self._reading_prompt_pages_seen,
            "/", pageThreshold(self))

        if self._reading_prompt_pages_seen >= pageThreshold(self) then
            self._reading_prompt_shown = true
            maybePrompt(self)
        end
    end)
    if not ok then
        logger.warn(LOG_PREFIX, source, "hook failed:", err)
    end
end

-- Patches the HardcoverApp CLASS (reached via the metatable of a live
-- instance, so no require() of hardcoverapp's own internals is needed).
-- Idempotent: patching the class once covers every future document, since
-- KOReader only ever has one HardcoverApp instance alive at a time.
local function installAppPatches(app)
    local AppClass = getmetatable(app)
    if not AppClass or AppClass._reading_prompt_patched then return end
    AppClass._reading_prompt_patched = true
    logger.info(LOG_PREFIX, "patching HardcoverApp class (onReaderReady/onPosUpdate/onPageUpdate)")

    local original_ready = AppClass.onReaderReady
    ---@diagnostic disable-next-line: duplicate-set-field
    AppClass.onReaderReady = function(self, ...)
        original_ready(self, ...)

        -- Some documents (seen with fixed-layout ones) fire onReaderReady
        -- twice in quick succession for the same file on a single open --
        -- without a guard, that ran the whole count-to-threshold cycle
        -- twice and showed the prompt twice back to back. Only really reset
        -- when this looks like a genuinely fresh open: a different file, or
        -- more than a few seconds since the last reset.
        local file = self.ui and self.ui.document and self.ui.document.file
        local now = os.time()
        local same_file = file and file == self._reading_prompt_last_file
        local recent = self._reading_prompt_last_ready_time
            and (now - self._reading_prompt_last_ready_time) < 3
        if same_file and recent then
            logger.info(LOG_PREFIX, "onReaderReady: duplicate fire for same file, ignoring")
            return
        end

        self._reading_prompt_last_file = file
        self._reading_prompt_last_ready_time = now
        self._reading_prompt_pages_seen = 0
        self._reading_prompt_last_page = nil
        self._reading_prompt_shown = false
        logger.info(LOG_PREFIX, "onReaderReady: counter reset, threshold =", pageThreshold(self))
    end

    -- "PosUpdate" (reflowable documents): a plain, never-reassigned method,
    -- safe to wrap once.
    local original_pos = AppClass.onPosUpdate
    ---@diagnostic disable-next-line: duplicate-set-field
    AppClass.onPosUpdate = function(self, arg1, page)
        local ok, err = pcall(original_pos, self, arg1, page)
        if not ok then
            logger.warn(LOG_PREFIX, "original onPosUpdate errored:", err)
        end
        handlePageSeen(self, page, "onPosUpdate")
    end

    -- "PageUpdate" (fixed-layout documents, and also fired by some
    -- reflowable-document code paths): AppClass.onPageUpdate is NOT a
    -- static method -- hardcoverapp's own initializePageUpdate() REASSIGNS
    -- it to a fresh debounce(2, pageUpdateEvent) closure every single time
    -- a book opens (main.lua's init() calls it). Wrapping onPageUpdate
    -- directly would get silently clobbered on the very next book, so
    -- wrapCurrentOnPageUpdate() below is called BOTH right now (this class
    -- patch runs after the CURRENT book's own init()/initializePageUpdate()
    -- already set the real closure once) AND every future time
    -- initializePageUpdate runs, so no book -- including this first one --
    -- goes unwrapped.
    local function wrapCurrentOnPageUpdate()
        local fresh_on_page_update = AppClass.onPageUpdate
        if type(fresh_on_page_update) ~= "function" then return end
        ---@diagnostic disable-next-line: duplicate-set-field
        AppClass.onPageUpdate = function(inner_self, page, ...)
            local ok, err = pcall(fresh_on_page_update, inner_self, page, ...)
            if not ok then
                logger.warn(LOG_PREFIX, "original onPageUpdate errored:", err)
            end
            handlePageSeen(inner_self, page, "onPageUpdate")
        end
    end

    local original_init_page_update = AppClass.initializePageUpdate
    ---@diagnostic disable-next-line: duplicate-set-field
    AppClass.initializePageUpdate = function(self, ...)
        original_init_page_update(self, ...)
        wrapCurrentOnPageUpdate()
    end

    wrapCurrentOnPageUpdate()
end

-- Adds the global on/off toggle to hardcoverapp's own Settings submenu, the
-- same way its own "Automatically link by ISBN" etc. checkboxes are built.
local function installMenuPatch(app)
    local menu_instance = app.menu
    if not menu_instance then return end
    local MenuClass = getmetatable(menu_instance)
    if not MenuClass or MenuClass._reading_prompt_patched then return end
    MenuClass._reading_prompt_patched = true
    logger.info(LOG_PREFIX, "patching HardcoverMenu class (Settings submenu)")

    local original = MenuClass.getSettingsSubMenuItems
    ---@diagnostic disable-next-line: duplicate-set-field
    MenuClass.getSettingsSubMenuItems = function(self)
        local items = original(self)
        table.insert(items, {
            text = _("Ask to mark as Currently Reading"),
            checked_func = function()
                return self.settings:readSetting(ASK_SETTING_KEY) ~= false
            end,
            callback = function()
                local enabled = self.settings:readSetting(ASK_SETTING_KEY) ~= false
                self.settings:updateSetting(ASK_SETTING_KEY, not enabled)
            end,
        })
        table.insert(items, {
            text_func = function()
                return T(_("Pages before asking: %1"), pageThreshold(self))
            end,
            enabled_func = function()
                return self.settings:readSetting(ASK_SETTING_KEY) ~= false
            end,
            keep_menu_open = true,
            callback = function(menu_instance)
                local SpinWidget = require("ui/widget/spinwidget")
                local spinner = SpinWidget:new {
                    value = pageThreshold(self),
                    value_min = 1,
                    value_max = 200,
                    value_step = 1,
                    value_hold_step = 10,
                    ok_text = _("Save"),
                    title_text = _("Pages before asking to mark as reading"),
                    callback = function(spin)
                        self.settings:updateSetting(PAGES_SETTING_KEY, spin.value)
                        menu_instance:updateItems()
                    end,
                }
                require("ui/uimanager"):show(spinner)
            end,
        })
        return items
    end
end

-- FileManager (the home/library screen) runs its OWN separate plugin-loading
-- pass in FileManager:init() (apps/filemanager/filemanager.lua), completely
-- independent from ReaderUI:init() -- it builds its own hardcoverapp
-- instance with its own .menu. Hooking only ReaderUI.init meant the class
-- patch (which is what actually changes the Settings submenu, since
-- getSettingsSubMenuItems is patched on the shared class table) never ran
-- until a book was opened at least once, which is why the menu items were
-- missing on a fresh KOReader start but appeared after visiting a book.
-- Hooking both means whichever one runs first does the (idempotent) patch.
local function patchHardcoverIfPresent(ui_instance)
    local ok, err = pcall(function()
        local app = ui_instance.hardcoverapp
        if not app then
            logger.info(LOG_PREFIX, "no hardcoverapp on this ui instance, skipping")
            return
        end
        installAppPatches(app)
        installMenuPatch(app)
    end)
    if not ok then
        logger.warn(LOG_PREFIX, "failed to apply:", err)
    end
end

local function installOnReaderUI()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    if not ok or not ReaderUI then return false end
    if ReaderUI._original_init_hardcover_reading_prompt_patch then return true end

    local original = ReaderUI.init
    ReaderUI._original_init_hardcover_reading_prompt_patch = original

    ---@diagnostic disable-next-line: duplicate-set-field
    ReaderUI.init = function(self, ...)
        original(self, ...)
        patchHardcoverIfPresent(self)
    end
    return true
end

local function installOnFileManager()
    local ok, FileManager = pcall(require, "apps/filemanager/filemanager")
    if not ok or not FileManager then return false end
    if FileManager._original_init_hardcover_reading_prompt_patch then return true end

    local original = FileManager.init
    FileManager._original_init_hardcover_reading_prompt_patch = original

    ---@diagnostic disable-next-line: duplicate-set-field
    FileManager.init = function(self, ...)
        original(self, ...)
        patchHardcoverIfPresent(self)
    end
    return true
end

local reader_ok = installOnReaderUI()
local fm_ok = installOnFileManager()
if not reader_ok then
    logger.warn(LOG_PREFIX, "could not patch ReaderUI")
end
if not fm_ok then
    logger.warn(LOG_PREFIX, "could not patch FileManager")
end
