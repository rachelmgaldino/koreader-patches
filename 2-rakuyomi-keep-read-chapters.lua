-- 2-rakuyomi-keep-read-chapters.lua
--
-- User patch for the "Rakuyomi" KOReader plugin: deletes read chapters as
-- you read, but keeps the last N read chapters on disk, so swiping back into
-- the previous chapter still lands on its last page.
--
-- Rakuyomi's own "Delete downloads after marking as read" deletes a chapter
-- the moment it is marked read. Its backend removes the CBZ together with its
-- .sdr sidecar, where KOReader keeps the last page, so going back downloads
-- the chapter again and opens it on page 1. That deletion runs inside the
-- backend, where a patch can't delay it: keep that setting OFF and use this
-- one instead.
--
-- Adds "Keep last read chapters" to rakuyomi's Settings, right under
-- "Preload chapters on reader open" (0 = off; saved in KOReader's own
-- settings, like rakuyomi's other reader-side options). Whenever a chapter
-- opens (next, previous, from the list or Continue reading), the chapter
-- N+1 before it is deleted if it is read and downloaded. Chapters left
-- behind by jumping around the chapter list stay until rakuyomi's Cleaner.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-keep-read-chapters.lua

local logger  = require("logger")
local lfs     = require("libs/libkoreader-lfs")
local Trapper = require("ui/trapper")

local LOG_PREFIX = "[rakuyomi-patch] keep-read-chapters:"
local SETTING_KEY = "rakuyomi_keep_read_chapters"
local DEFAULT_KEEP = 1

local State = { path_added = false }

-- Same package.path race as the other rakuyomi patches: rakuyomi's modules
-- are required bare, relying on its plugin directory already being on
-- package.path, which is only guaranteed once rakuyomi itself has loaded.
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

local function installAll()
    local ChapterListing = requireRakuyomiModule("ChapterListing")
    local Settings = requireRakuyomiModule("Settings")
    if not (ChapterListing and Settings) then return false end

    local ok, err = pcall(function()
        -- Both already loaded by ChapterListing.lua itself.
        local Backend = require("Backend")
        local findPreviousChapter = require("chapters/findPreviousChapter")

        for i, tuple in ipairs(Settings.setting_value_definitions) do
            if tuple[1] == "preload_chapters" then
                table.insert(Settings.setting_value_definitions, i + 1, {
                    SETTING_KEY,
                    {
                        type = "integer",
                        title = "Keep last read chapters (0 = off)",
                        min_value = 0,
                        max_value = 10,
                        unit = "chapters",
                        default = DEFAULT_KEEP,
                        is_local = true,
                    },
                })
                break
            end
        end

        local original = ChapterListing.openChapterOnReader
        ---@diagnostic disable-next-line: duplicate-set-field
        ChapterListing.openChapterOnReader = function(self, chapter, download_job, on_opened)
            local keep = G_reader_settings:readSetting(SETTING_KEY, DEFAULT_KEEP)
            if keep > 0 then
                -- Trapper:wrap logs any error instead of raising it, so a
                -- failed deletion never stops the chapter from opening.
                Trapper:wrap(function()
                    local old = chapter
                    for _ = 1, keep + 1 do
                        old = old and findPreviousChapter(self.chapters, old)
                    end
                    if old and old.read and old.downloaded then
                        local response = Backend.revokeChapter(old.source_id, old.manga_id, old.id)
                        if response.type == "SUCCESS" then
                            old.downloaded = false
                            -- downloadChapter reopens chapter.file without
                            -- checking it still exists.
                            old.file = nil
                        end
                    end
                end)
            end
            return original(self, chapter, download_job, on_opened)
        end
    end)

    if not ok then
        logger.warn(LOG_PREFIX, "failed to patch rakuyomi:", err)
    end
    return true
end

if not installAll() then
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not installAll() then
            logger.warn(LOG_PREFIX, "rakuyomi.koplugin not found, giving up")
        end
    end)
end
