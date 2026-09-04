-- 2-rakuyomi-tracking-sync-notify.lua
--
-- User patch for the "Rakuyomi" KOReader plugin: shows a notification
-- confirming a chapter's progress actually synced to a tracking service
-- (AniList etc.), same as the old anilistsync.koplugin used to. Native
-- tracking's own "Auto sync reading progress" setting (on by default)
-- works silently -- it fires a fire-and-forget task inside Rakuyomi's
-- Rust backend the instant a chapter is marked read, with no way for
-- Lua code to observe it starting or finishing. There's nothing to hook
-- to detect "did the silent one just work" -- so instead this patch
-- triggers its OWN sync explicitly, right after a genuine chapter
-- completion, using the same Backend.syncTrackingBindings call
-- Rakuyomi's own "Push progress" button uses -- which DOES return a
-- real, synchronous result we can show.
--
-- If Rakuyomi's own "Auto sync reading progress" is also on, every
-- chapter will push twice (their silent background one, plus this
-- patch's explicit one) -- harmless (pushing the same progress twice is
-- a no-op on AniList's end) but redundant. This patch does NOT touch
-- that setting itself -- patches have no "on removed" hook, so a change
-- made here would have no way to undo itself if this file is ever
-- deleted. Turn "Auto sync reading progress" off yourself if you want
-- to avoid the redundant push: Rakuyomi's Library screen -> menu icon
-- (top-left) -> "Tracking" -> it's the first toggle on that screen.
--
-- Hooks Backend.markChapterAsRead the same way anilistsync.koplugin
-- did: value == false is an explicit manual "mark unread", excluded.
-- Silently skips mangas with no tracking binding at all, so you're not
-- getting a notification for every chapter of every untracked manga.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-tracking-sync-notify.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local Notification = require("ui/widget/notification")
local _ = require("gettext")
local T = require("ffi/util").template

local LOG_PREFIX = "[rakuyomi-patch] tracking-sync-notify:"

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

-- The actual sync + notification, triggered right after a genuine
-- chapter-read completion.
local function syncAndNotify(source_id, manga_id)
    local Backend = requireRakuyomiModule("Backend")
    if not Backend then return end

    local response = Backend.syncTrackingBindings(source_id, manga_id, nil, "push")
    if not response or response.type ~= "SUCCESS" then
        logger.warn(LOG_PREFIX, "sync failed:", response and response.message)
        return
    end

    local results = response.body or {}
    if #results == 0 then
        -- No tracking binding for this manga at all -- stay silent,
        -- same as anilistsync did for unlinked books.
        return
    end

    -- Wording deliberately matches the old anilistsync.koplugin's
    -- notification ("AniList: chapter 12 synced") rather than reusing
    -- Rakuyomi's own result.message, which reads "Pushed progress to
    -- AniList" -- no chapter number, and phrased from the backend's
    -- point of view. The chapter number isn't in that message string at
    -- all, so it's rebuilt here from the result's own remote_progress
    -- field (what the tracker now says it's on), falling back to
    -- local_progress, and finally to Rakuyomi's own message if neither
    -- number came back.
    local TrackingServices = requireRakuyomiModule("TrackingServices")
    -- Translated OUTSIDE the loop on purpose: `_` is gettext at file
    -- scope, but `for _, result in ipairs(...)` rebinds `_` to the loop
    -- index inside the loop body, so calling `_("...")` in there is
    -- calling a number. That error got swallowed by the pcall around
    -- this function and silently killed the notification.
    local sync_fmt = _("%1: chapter %2 synced")
    local messages = {}
    for _, result in ipairs(results) do
        local label = (TrackingServices and TrackingServices.getLabel(result.service))
            or tostring(result.service)
        local progress = result.remote_progress or result.local_progress
        if progress then
            table.insert(messages, T(sync_fmt, label, progress))
        else
            table.insert(messages, result.message)
        end
    end
    UIManager:show(Notification:new {
        text = table.concat(messages, "\n"),
    })
end

local function patchBackend()
    local Backend = requireRakuyomiModule("Backend")
    if not Backend then return false end
    if Backend._tracking_sync_notify_patched then return true end
    Backend._tracking_sync_notify_patched = true
    logger.info(LOG_PREFIX, "patching Backend.markChapterAsRead")

    local original = Backend.markChapterAsRead
    ---@diagnostic disable-next-line: duplicate-set-field
    Backend.markChapterAsRead = function(source_id, manga_id, chapter_id, value)
        local result = original(source_id, manga_id, chapter_id, value)

        -- value == false is an explicit manual "mark unread" -- only a
        -- genuine completion (value left nil, or true) should sync.
        if value == false then return result end

        local ok, err = pcall(syncAndNotify, source_id, manga_id)
        if not ok then
            logger.warn(LOG_PREFIX, "sync hook failed:", err)
        end

        return result
    end
    return true
end

local function installAll()
    return patchBackend()
end

if not installAll() then
    UIManager:scheduleIn(2, function()
        if not installAll() then
            logger.warn(LOG_PREFIX, "rakuyomi.koplugin not found or not fully patched, giving up")
        end
    end)
end
