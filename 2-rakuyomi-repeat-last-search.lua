-- 2-rakuyomi-repeat-last-search.lua
--
-- User patch for the "Rakuyomi" KOReader plugin: remembers the last text you
-- searched for on the Library screen and pre-fills it the next time you open
-- the search box, so re-running (or lightly tweaking) the same search
-- doesn't mean retyping the whole title from scratch.
--
-- LibraryView:searchMangas(search_text, exclude) -- the single place every
-- search actually goes through -- is wrapped to save search_text into
-- G_reader_settings. LibraryView:openSearchMangasDialog() builds the actual
-- InputDialog inline (its own hand-built title/hint/buttons), so instead of
-- duplicating that whole function just to add one field -- fragile against
-- future rakuyomi updates -- this patch briefly swaps out InputDialog.new
-- for the single, synchronous call that function makes to it, injects the
-- saved text as the initial `input`, then immediately restores the real
-- constructor. Safe because KOReader is cooperatively single-threaded and
-- openSearchMangasDialog never yields (no Trapper/coroutine) between
-- "install the override" and "the one InputDialog:new call happens".
--
-- Since the box now fills itself in automatically, this also adds a "Clear"
-- button next to it (same interception point -- appended to the dialog's
-- own button table before construction) so starting a completely new search
-- doesn't mean manually backspacing through the old one first.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-repeat-last-search.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")
local lfs    = require("libs/libkoreader-lfs")

local LOG_PREFIX = "[rakuyomi-patch] repeat-last-search:"
local LAST_SEARCH_KEY = "rakuyomi_patch_last_search_text"

local State = { path_added = false }

-- Same package.path race as the other rakuyomi patches (show-source,
-- logger-error-fix): rakuyomi's own modules are required bare, relying on
-- its plugin directory already being on package.path -- only guaranteed
-- once rakuyomi itself has loaded.
local function addRakuyomiToPackagePath()
    if State.path_added then return end
    local plugin_path = "plugins/rakuyomi.koplugin"
    if lfs.attributes(plugin_path, "mode") ~= "directory" then return end
    package.path = plugin_path .. "/?.lua;" .. package.path
    State.path_added = true
end

local function requireRakuyomiModule(name)
    local ok, mod = pcall(require, name)
    if ok and mod then return mod end
    addRakuyomiToPackagePath()
    local ok2, mod2 = pcall(require, name)
    if ok2 and mod2 then return mod2 end
    return nil
end

local function installSearchTextPersistence(LibraryView)
    if LibraryView._original_searchMangas_rakuyomi_patch then return true end
    local original = LibraryView.searchMangas
    LibraryView._original_searchMangas_rakuyomi_patch = original

    ---@diagnostic disable-next-line: duplicate-set-field
    LibraryView.searchMangas = function(self, search_text, exclude)
        if search_text and search_text ~= "" then
            G_reader_settings:saveSetting(LAST_SEARCH_KEY, search_text)
        end
        return original(self, search_text, exclude)
    end
    return true
end

local function installSearchDialogPrefill(LibraryView)
    if LibraryView._original_openSearchMangasDialog_rakuyomi_patch then return true end
    local original = LibraryView.openSearchMangasDialog
    LibraryView._original_openSearchMangasDialog_rakuyomi_patch = original

    ---@diagnostic disable-next-line: duplicate-set-field
    LibraryView.openSearchMangasDialog = function(self, ...)
        local last_text = G_reader_settings:readSetting(LAST_SEARCH_KEY, "")
        local _ = requireRakuyomiModule("gettext+") or function(s) return s end

        local InputDialog = require("ui/widget/inputdialog")
        local real_new = InputDialog.new

        InputDialog.new = function(cls, o)
            InputDialog.new = real_new -- one-shot: restore before anything else can run

            if o and o.input == nil and last_text ~= "" then
                o.input = last_text
            end

            -- Forward reference: the "Clear" button's callback needs the
            -- constructed dialog instance, but that instance doesn't exist
            -- until after real_new() returns below. Lua closures capture
            -- this local by reference, so filling it in after construction
            -- still works once the button is actually tapped later on.
            local dialog_ref
            if o and o.buttons then
                table.insert(o.buttons, {
                    {
                        text = _("Clear"),
                        callback = function()
                            if dialog_ref then
                                dialog_ref:setInputText("")
                            end
                        end,
                    },
                })
            end

            local instance = real_new(cls, o)
            dialog_ref = instance
            return instance
        end

        local ok, err = pcall(original, self, ...)

        -- Safety net: if the constructor was never reached (e.g. the
        -- original function errored first), make sure we don't leave
        -- InputDialog.new permanently overridden.
        InputDialog.new = real_new

        if not ok then
            logger.warn(LOG_PREFIX, "openSearchMangasDialog failed:", err)
        end
    end
    return true
end

local function installAll()
    local LibraryView = requireRakuyomiModule("LibraryView")
    if not LibraryView then return false end

    local ok, err = pcall(function()
        installSearchTextPersistence(LibraryView)
        installSearchDialogPrefill(LibraryView)
    end)

    if not ok then
        logger.warn(LOG_PREFIX, "failed to patch LibraryView:", err)
        return false
    end
    return true
end

if not installAll() then
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not installAll() then
            logger.warn(LOG_PREFIX, "rakuyomi.koplugin not found or not fully patched, giving up")
        end
    end)
end
