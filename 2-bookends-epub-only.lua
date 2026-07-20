-- 2-bookends-epub-only.lua
--
-- User patch: restricts the third-party "Bookends" footer/overlay plugin to
-- EPUB documents only, so it doesn't need to be manually toggled off every
-- time a CBZ (or any other non-epub) file is opened.
--
-- Bookends keeps a single GLOBAL "enabled" toggle (bookends.koplugin/main.lua,
-- Bookends:loadSettings -> self.enabled), persisted to settings/bookends.lua
-- and re-read fresh every time a document opens (Bookends:init calls
-- loadSettings). There's no per-format restriction built in, so manually
-- disabling it for one CBZ leaves it disabled for the next EPUB too (it's the
-- same flag), which is exactly the back-and-forth this patch removes.
--
-- Bookends' own module (main.lua) isn't something this patch reaches into
-- directly -- its class lives under the generic module name "main", which
-- every koplugin also uses for its own entry file, far too collision-prone to
-- require by name. Instead this hooks the one core choke point where ALL
-- plugin modules -- including bookends -- get attached to a freshly opened
-- document: ReaderUI:init() (frontend/apps/reader/readerui.lua), whose
-- "koreader plugins" loop calls self:registerModule(name, instance), which
-- sets self[name] = instance (registerModule, readerui.lua:92-96). By the
-- time our wrapper's call to the real init() returns, self.bookends (if the
-- plugin is installed) has already run its own :init()/loadSettings(), so
-- overriding self.bookends.enabled here -- in-memory only -- lands after
-- bookends has set its own state and isn't clobbered by anything later in the
-- same init().
--
-- Only the in-memory flag is touched -- the user's actual saved preference
-- (their real intent, from the last time they used the menu toggle on an
-- allowed-format document) is left completely alone in settings/bookends.lua,
-- so it's restored as-is the next time an allowed document is opened.
--
-- Add more extensions to ALLOWED_FORMATS below if you want bookends active on
-- formats besides EPUB.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-bookends-epub-only.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")

local LOG_PREFIX = "[bookends-patch] epub-only:"
local ALLOWED_FORMATS = { epub = true }

local function currentExtension(document)
    local file = document and document.file
    if not file then return nil end
    return (file:match("%.([^.%/\\]+)$") or ""):lower()
end

local function installPatch()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    if not ok or not ReaderUI then return false end
    if ReaderUI._original_init_bookends_patch then return true end

    local original = ReaderUI.init
    ReaderUI._original_init_bookends_patch = original

    ---@diagnostic disable-next-line: duplicate-set-field
    ReaderUI.init = function(self, ...)
        original(self, ...)

        local ok2, err = pcall(function()
            if not self.bookends then return end
            local ext = currentExtension(self.document)
            if ext and not ALLOWED_FORMATS[ext] then
                self.bookends.enabled = false
            end
        end)
        if not ok2 then
            logger.warn(LOG_PREFIX, "failed to apply format restriction:", err)
        end
    end
    return true
end

if not installPatch() then
    logger.warn(LOG_PREFIX, "could not patch ReaderUI; bookends format restriction not applied")
end
