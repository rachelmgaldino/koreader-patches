-- 2-rakuyomi-logger-error-fix.lua
--
-- User patch: fixes a crash in the "Rakuyomi" KOReader plugin caused by a
-- typo in its own code. At least five of its background job files --
-- jobs/RefreshLibraryChapters.lua, RefreshLibraryDetails.lua,
-- DownloadChapter.lua, DownloadUnreadChapters.lua,
-- DownloadScanlatorChapters.lua -- call `logger.error(...)` in their error
-- handling path, but KOReader's logger module has never had a function by
-- that name (only dbg/info/warn/err -- see frontend/logger.lua). Calling a
-- nil field crashes the WHOLE APP, confirmed via crash.log:
--
--   ./luajit: plugins/rakuyomi.koplugin/jobs/RefreshLibraryChapters.lua:27:
--   attempt to call field 'error' (a nil value)
--   stack traceback:
--       .../RefreshLibraryChapters.lua:27: in function 'start'
--       .../RefreshLibraryChapters.lua:15: in function 'new'
--       .../LibraryView.lua:1277: in function 'refreshAllChapters'
--       ...
--
-- This fires whenever one of those background jobs' backend call fails for
-- any reason -- a network timeout ("deadline has elapsed"), a backend
-- error, etc. -- which happens often, since these jobs run routinely while
-- browsing the library, searching, or opening settings.
--
-- Fix: alias the missing logger.error to the real logger.err on the shared
-- logger module. Since every file (Rakuyomi's included) requires the same
-- singleton table, this one alias covers all five known call sites, plus
-- any future code with the same typo, without touching Rakuyomi's own
-- files at all.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-rakuyomi-logger-error-fix.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).

local logger = require("logger")

---@diagnostic disable-next-line: duplicate-set-field
if not logger.error then
    logger.error = logger.err
end
