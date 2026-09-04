-- 2-rakuyomi-tracking-badge.lua
--
-- User patch for the "Rakuyomi" KOReader plugin: shows a badge icon on
-- already-tracked mangas' titles in the library grid/list, so it's
-- obvious at a glance which ones are linked to a tracking service
-- (AniList, MyAnimeList, ...) without opening each one's Tracking menu.
-- Same idea as the old anilistsync.koplugin's library badge, adapted for
-- Rakuyomi's own native tracking feature (v1.39.x) now that plugin is
-- discontinued.
--
-- Why this can't just re-query "is this linked?" for every manga on
-- every render, the way the old plugin's local-settings check could:
-- Rakuyomi's backend only exposes tracking bindings ONE manga at a time
-- (GET /mangas/{source_id}/{manga_id}/tracking -- Backend.
-- getTrackingBindings) -- there's no "list every linked manga" endpoint.
-- And Backend.requestJson is fully synchronous (see 2-rakuyomi-shorten-
-- timeout.lua's own header for that story) -- calling it once per manga
-- while building the library list would freeze the UI for the whole
-- library's worth of round trips, every time the list rebuilds.
--
-- Fix: a small local cache (a LuaSettings file, source_id:manga_id ->
-- linked true/false) populated as a side effect of calls the rest of
-- Rakuyomi's own Tracking UI already makes -- patches Backend.
-- getTrackingBindings/linkTrackingBinding/unlinkTrackingBinding once,
-- at the lowest level so every call site benefits (the Tracking menu's
-- own screens already call getTrackingBindings on open) -- no extra
-- network calls of our own. The library badge then just reads this
-- local cache -- instant, no network involved during list rendering.
--
-- KNOWN LIMITATION: a manga you linked before this patch was ever
-- installed won't show the badge until you open its Tracking menu once
-- after installing -- that's the first time this patch has a chance to
-- learn about it. After that it's cached and stays accurate.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-tracking-badge.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

-- TWEAK: the marker put in front of a tracked manga's title.
--
-- Deliberately NOT a Nerd Font glyph by default. The first version used
-- Rakuyomi's own Icons.SYNC (U+F46A) and it never appeared on screen,
-- even though diagnostic logging proved the badge was being applied to
-- the right items -- this device's UI font is remapped by the user's own
-- 2--ui-font.lua patch, and the Private Use Area glyph doesn't survive
-- that. U+2605 BLACK STAR is a plain Unicode symbol present in Noto Sans
-- and effectively every fallback, so it renders regardless of which UI
-- font is selected.
--
-- Swap this for any character (or a Nerd Font glyph, if one renders for
-- you -- check with the Icon Browser plugin first).
-- Written as raw UTF-8 bytes rather than a \u{} escape, matching the
-- style the other patches in this collection use.
local BADGE_TEXT = "\xE2\x98\x85 " -- U+2605 ★

local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")

local LOG_PREFIX = "[rakuyomi-patch] tracking-badge:"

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

-- ── Local "is this manga linked to anything?" cache ─────────────────────

local Cache = {}
local cache_settings

local function cacheSettings()
    cache_settings = cache_settings
        or LuaSettings:open(DataStorage:getSettingsDir() .. "/rakuyomi_tracking_cache.lua")
    return cache_settings
end

local function cacheKey(source_id, manga_id)
    return tostring(source_id) .. ":" .. tostring(manga_id)
end

-- DIAGNOSTIC: set false once the badge is confirmed working, to stop the
-- extra log noise. Left switchable rather than deleted because this is
-- exactly the information that was missing while debugging it.
local DEBUG_CACHE = true

function Cache.isLinked(source_id, manga_id)
    local k = cacheKey(source_id, manga_id)
    local v = cacheSettings():readSetting(k)
    if DEBUG_CACHE then
        logger.info(LOG_PREFIX, "isLinked? key=[" .. k .. "] value=" .. tostring(v))
    end
    return v == true
end

function Cache.setLinked(source_id, manga_id, linked)
    local s = cacheSettings()
    local k = cacheKey(source_id, manga_id)
    if DEBUG_CACHE then
        logger.info(LOG_PREFIX, "setLinked key=[" .. k .. "] linked=" .. tostring(linked))
    end
    if linked then
        s:saveSetting(k, true)
    else
        s:delSetting(k)
    end
    s:flush()
end

-- ── Refresh the on-screen library after a link/unlink actually happens ─
--
-- Finds the live LibraryView on KOReader's window stack by its
-- `name = "library_view"` field (LibraryView.lua:73) and rebuilds its
-- item list, so a just-linked/unlinked manga's badge updates immediately
-- instead of waiting for some unrelated refresh (backing out and back
-- in, etc). Deliberately triggered from inside the Backend.
-- linkTrackingBinding/unlinkTrackingBinding wrappers below -- the
-- moment we already know for certain the change actually succeeded --
-- rather than Rakuyomi's own TrackingMenu on_pull_completed callback,
-- which turned out to fire too early to be useful here: tracing
-- TrackingMenu.showTrackingCandidates shows it's called the moment the
-- search-results dialog is BUILT, before the user has even picked a
-- candidate to link to, let alone before the link call itself runs.
local function findLibraryView()
    local UIManager = require("ui/uimanager")
    for i = #UIManager._window_stack, 1, -1 do
        local entry = UIManager._window_stack[i]
        if entry.widget and entry.widget.name == "library_view" then
            return entry.widget
        end
    end
    return nil
end

local function refreshLibraryView()
    local UIManager = require("ui/uimanager")
    local lv = findLibraryView()
    if lv then
        lv:updateItems()
        UIManager:setDirty(lv, "ui")
    end
end

-- ── Keep the cache warm off the back of Rakuyomi's own tracking calls ──

local function patchBackendCacheHooks()
    local Backend = requireRakuyomiModule("Backend")
    if not Backend then return false end
    if Backend._tracking_badge_patched then return true end
    Backend._tracking_badge_patched = true
    logger.info(LOG_PREFIX, "patching Backend tracking calls")

    local original_get = Backend.getTrackingBindings
    ---@diagnostic disable-next-line: duplicate-set-field
    Backend.getTrackingBindings = function(source_id, manga_id)
        local response = original_get(source_id, manga_id)
        local ok, err = pcall(function()
            if response and response.type == "SUCCESS" then
                Cache.setLinked(source_id, manga_id, response.body and #response.body > 0)
            end
        end)
        if not ok then logger.warn(LOG_PREFIX, "cache update (get) failed:", err) end
        return response
    end

    local original_link = Backend.linkTrackingBinding
    ---@diagnostic disable-next-line: duplicate-set-field
    Backend.linkTrackingBinding = function(source_id, manga_id, candidate)
        local response = original_link(source_id, manga_id, candidate)
        local ok, err = pcall(function()
            if response and response.type == "SUCCESS" then
                Cache.setLinked(source_id, manga_id, true)
                refreshLibraryView()
            end
        end)
        if not ok then logger.warn(LOG_PREFIX, "cache update (link) failed:", err) end
        return response
    end

    -- Unlinking only removes ONE service's binding -- a manga could still
    -- have others linked, so re-check with the real backend rather than
    -- assuming false. Only fires on an explicit user action, not a hot
    -- render path, so one extra blocking call here is fine.
    local original_unlink = Backend.unlinkTrackingBinding
    ---@diagnostic disable-next-line: duplicate-set-field
    Backend.unlinkTrackingBinding = function(source_id, manga_id, service)
        local response = original_unlink(source_id, manga_id, service)
        local ok, err = pcall(function()
            if response and response.type == "SUCCESS" then
                local check = Backend.getTrackingBindings(source_id, manga_id)
                if check and check.type == "SUCCESS" then
                    Cache.setLinked(source_id, manga_id, check.body and #check.body > 0)
                end
                refreshLibraryView()
            end
        end)
        if not ok then logger.warn(LOG_PREFIX, "cache update (unlink) failed:", err) end
        return response
    end

    return true
end

-- ── The badge itself ────────────────────────────────────────────────────

local function patchLibraryItemBadges()
    local LibraryView = requireRakuyomiModule("LibraryView")
    if not LibraryView then return false end
    if LibraryView._tracking_badge_patched then return true end
    LibraryView._tracking_badge_patched = true
    logger.info(LOG_PREFIX, "patching LibraryView.generateItemTableFromMangas")

    local badge = BADGE_TEXT

    local original = LibraryView.generateItemTableFromMangas
    ---@diagnostic disable-next-line: duplicate-set-field
    LibraryView.generateItemTableFromMangas = function(self, mangas)
        local item_table = original(self, mangas)
        local ok, err = pcall(function()
            -- Goes in the title text, in every view mode. An earlier
            -- version put it in `item.mandatory` for grid mode instead,
            -- on the theory that the chip over the cover was the reliably
            -- rendered field -- that was wrong twice over: MenuItemGrid
            -- reserves tile height for EITHER the title OR the metadata
            -- chip (`text_height` is 44 when show_title, else 20 when
            -- show_metadata), so with titles on, an added mandatory chip
            -- has no reserved space in the fixed-height tile and gets
            -- clipped. The title, by contrast, always has its space and
            -- always renders -- so it's the right target everywhere.
            local mode = self:getLibraryViewMode()
            local total, badged = 0, 0
            for _, item in ipairs(item_table) do
                local manga = item.manga
                total = total + 1
                if manga and manga.source and Cache.isLinked(manga.source.id, manga.id) then
                    item.text = badge .. item.text
                    badged = badged + 1
                end
            end
            logger.info(LOG_PREFIX, "badge pass: mode=" .. tostring(mode)
                .. " items=" .. total .. " badged=" .. badged)
        end)
        if not ok then logger.warn(LOG_PREFIX, "badge render failed:", err) end
        return item_table
    end
    return true
end

local function installAll()
    local a = patchBackendCacheHooks()
    local b = patchLibraryItemBadges()
    return a and b
end

if not installAll() then
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(2, function()
        if not installAll() then
            logger.warn(LOG_PREFIX, "rakuyomi.koplugin not found or not fully patched, giving up")
        end
    end)
end
