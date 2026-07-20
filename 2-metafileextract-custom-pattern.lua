-- 2-metafileextract-custom-pattern.lua
--
-- User patch for the "metafileextract" KOReader plugin: teaches its filename
-- parser my own naming convention instead of its built-in "Title - Author -
-- Keywords - Series #N" scheme. Files like
-- "Frieren, Vol. 4 - Kanehito Yamada P(189).cbz" are read as Title "Frieren,
-- Vol. 4", Authors "Kanehito Yamada", Series "Frieren", Series index 4 --
-- the trailing "P(189)" page-count workaround is discarded, not stored.
-- Patches parseFilename/extractMetadataFromFilename via debug-upvalue
-- injection (the plugin keeps them private, so they can't be reassigned the
-- normal way), so this survives a future main.lua update. Covers "Rename for
-- MetaFileExtract", "Extract Metadata From Filenames", and folder-inference
-- for "Rename All Files in Folder"; the batch-rename numbering itself still
-- uses the plugin's own untouched trailing-number sniffer (extractDecimalNumber),
-- which would read "189" off "P(189)" rather than "4" off "Vol. 4" if you ever
-- use that feature to renumber a whole series folder.
--
-- INSTALL: copy this file into your KOReader settings directory under
-- "patches/", e.g. koreader/patches/2-metafileextract-custom-pattern.lua
-- (the "2-" prefix runs it once KOReader's own UI is up; see KOReader's
-- "User patches" wiki page for details on the numbering).
--
-- TWEAK: edit the two match() patterns in customParse() below -- the outer
-- "<Title> - <Author> P(<pages>)" split, and the inner "<Series>, Vol. <N>"
-- match inside the Title -- if the naming convention ever changes.

local userpatch = require("userpatch")
local logger = require("logger")

local function trim(s)
    return s:match("^%s*(.-)%s*$") or ""
end

local function stripExtension(filename)
    return filename:match("^(.+)%.[^%.]+$") or filename
end

-- "<Title> - <Author> P(<pages>)" -> title/authors/series/series_index
local function customParse(filename)
    local base = stripExtension(filename)

    local titlePart, authorPart = base:match("^(.-)%s%-%s(.-)%s+[Pp]%(%d+%)%s*$")
    if not titlePart then
        -- Tolerate files without the "P(pages)" suffix too.
        titlePart, authorPart = base:match("^(.-)%s%-%s(.-)%s*$")
    end

    if not titlePart then
        return { title = trim(base) }
    end

    local meta = { title = trim(titlePart), authors = trim(authorPart) }

    -- "<Series>, Vol. <N>" embedded in the title -> series + series_index.
    -- Title itself is left intact (e.g. "Frieren, Vol. 4").
    local seriesName, seriesNum = meta.title:match("^(.-),%s*[Vv]ol%.?%s*(%d+[.,]?%d*)%s*$")
    if seriesName then
        meta.series = trim(seriesName)
        meta.series_index = tonumber((seriesNum:gsub(",", ".")))
    end

    return meta
end

local function metaFileExtractCustomPattern(plugin)
    local ok, err = pcall(function()
        -- parseFilename: shared upvalue of showRenameForm() and showExtractPreview()
        if plugin.showRenameForm then
            local _, idx = userpatch.getUpValue(plugin.showRenameForm, "parseFilename")
            if idx then
                userpatch.replaceUpValue(plugin.showRenameForm, idx, customParse)
            else
                logger.warn("MetaFileExtract custom pattern: parseFilename upvalue not found")
            end
        end

        -- extractMetadataFromFilename: only reachable via inferFolderMetadata,
        -- which is itself only reachable via showBatchRenameForm.
        if plugin.showBatchRenameForm then
            local inferFolderMetadata = userpatch.getUpValue(plugin.showBatchRenameForm, "inferFolderMetadata")
            if inferFolderMetadata then
                local _, idx = userpatch.getUpValue(inferFolderMetadata, "extractMetadataFromFilename")
                if idx then
                    userpatch.replaceUpValue(inferFolderMetadata, idx, customParse)
                else
                    logger.warn("MetaFileExtract custom pattern: extractMetadataFromFilename upvalue not found")
                end
            else
                logger.warn("MetaFileExtract custom pattern: inferFolderMetadata upvalue not found")
            end
        end
    end)
    if not ok then
        logger.warn("MetaFileExtract custom pattern: failed to apply", err)
    end
end

userpatch.registerPatchPluginFunc("metafileextract", metaFileExtractCustomPattern)
