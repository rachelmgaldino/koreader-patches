-- 2-rakuyomi-shorten-timeout.lua
--
-- User patch for the "Rakuyomi" KOReader plugin: shortens how long KOReader
-- will freeze up waiting on a stuck backend request.
--
-- Every single call Rakuyomi makes to its local backend server -- settings,
-- search, library refresh/poll, downloads, everything -- funnels through
-- one function, Backend.requestJson(request) (Backend.lua). That call is
-- fully synchronous: it blocks KOReader's one and only UI thread until the
-- backend responds or the request's own timeout elapses. Most call sites
-- (Settings:fetchAndShow, UpdateChecker:_checkForUpdates, Job:poll's
-- once-a-second status check, etc.) never set request.timeout at all, which
-- per Backend.lua's own docs falls back to "usually 60 seconds" -- so one
-- slow/stuck request can lock up the whole reader for up to a minute, with
-- zero feedback until it finally gives up.
--
-- This patch wraps Backend.requestJson so that any request which didn't
-- already specify its own timeout gets a much shorter one instead. It only
-- fills in a *missing* value -- requests that already set an explicit
-- timeout (the 1s health-check, the 5s startup-log drain, the 120s update
-- installer) are left completely alone.
--
-- Trade-off (explicitly accepted): a genuinely slow-but-working request --
-- e.g. searching a sluggish source over bad wifi -- may now fail sooner
-- than it would have before, instead of eventually succeeding after a long
-- wait. Given how often these freezes were happening, failing fast (so you
-- can just retry) beats a multi-minute frozen reader.
--
-- Tweak DEFAULT_TIMEOUT_SECONDS below if 10s ends up too short (or too
-- lenient) in practice.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-shorten-timeout.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")
local lfs    = require("libs/libkoreader-lfs")

local LOG_PREFIX = "[rakuyomi-patch] shorten-timeout:"
local DEFAULT_TIMEOUT_SECONDS = 10

local State = { path_added = false }

-- Same package.path race as the other rakuyomi patches: Backend.lua is
-- required bare by rakuyomi's own code, relying on its plugin directory
-- already being on package.path -- only guaranteed once rakuyomi itself has
-- loaded.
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
    local Backend = requireRakuyomiModule("Backend")
    if not Backend then return false end

    local ok, err = pcall(function()
        if Backend._original_requestJson_rakuyomi_patch then return end
        local original = Backend.requestJson
        Backend._original_requestJson_rakuyomi_patch = original

        ---@diagnostic disable-next-line: duplicate-set-field
        Backend.requestJson = function(request)
            if request.timeout == nil then
                request.timeout = DEFAULT_TIMEOUT_SECONDS
            end
            return original(request)
        end
    end)

    if not ok then
        logger.warn(LOG_PREFIX, "failed to patch Backend:", err)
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
