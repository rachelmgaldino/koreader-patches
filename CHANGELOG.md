# Changelog

## 2026-12-16

- **`2-rakuyomi-keep-read-chapters.lua`: new.** Adds "Keep last read
  chapters" to rakuyomi's Settings, under "Preload chapters on reader open"
  (default 1, 0 = off). Whenever a chapter opens, the read chapter N+1
  before it is deleted, so the last N read chapters stay on disk with their
  saved page. Replaces rakuyomi's "Delete downloads after marking as read",
  which deletes a chapter and its saved page as soon as it is marked read,
  so going back reopened the previous chapter on page 1.

Compatibility pass for bookshelf 6.9.0 (from 4.4.1) and bookends 5.31.0
(from 5.22.0).

- **`2-hardcoverapp-safe-pagemap.lua`: now tracked here.** Written and
  installed on the Kindle in March 2026 but never committed. It makes
  hardcoverapp's `PageMapper:usePageMap` and `cachePageMap` check that the
  page map exists before using it, so a missing one no longer raises a Lua
  error during sync.
- **`2-bookshelf-add-to-tbr.lua`: the TBR button is back, as an action
  card.** Bookshelf 6.x replaced the Edit tab's Favourite /
  Remove-from-history row, which this patch rebuilt by hand, with an
  Actions grid, so the patch found nothing to replace and the button
  disappeared (no crash, only a log warning). The action is now registered
  through core KOReader's `FileManager:addFileDialogButtons`, which
  bookshelf shows as a card in that grid and KOReader shows in its own
  long-press menu. Its label follows the book: "Add to TBR" or "Remove
  from TBR".
- **`2-bookshelf-add-to-tbr.lua`: cover badge fixed and resized.** The badge
  went into `_overhang_glyph_widgets` (the glyphs bookshelf repaints during
  its cover-opening effect) without a `FrameContainer`, so it had no painted
  position and was most likely repainted at the screen's top-left corner.
  It is now wrapped like bookshelf's own Favourites badge, and sized from
  bookshelf's new mark width instead of the card width, so it matches the
  heart beside it again.
- **`2-bookshelf-on-hold-stripes.lua`: passes `surface` through.** Bookshelf
  6.x calls `CoverProgress.decide(book, surface)`; the wrapper dropped
  `surface`, so spine shelves read the covers' mark settings and on-hold
  spines lost their fade. Spine shelves now keep bookshelf's own fade, and
  covers keep the stripes.
- **`2-bookends-epub-only.lua` retired (renamed `.disabled`).** Bookends
  5.31.0 can hide itself per file type ("Auto preset by file type" with a
  CBZ rule set to Hidden), using its own flag that nothing resets. The
  patch only overrode the in-memory toggle, which Bookends re-reads from
  its saved settings whenever it schedules a repaint, after waking from
  sleep for one, so the native rule is also the more reliable one.

## 2026-07-20

- **Added README** documenting all patches — what each targets, what it
  does, install instructions, and the conventions used across the
  collection.
- **Fixed README links** for bookshelf/bookends/rakuyomi/hardcoverapp that
  were placeholders pointing at the main `koreader/koreader` repo instead
  of each plugin's actual source.
- **Added `2-bookshelf-rakuyomi-reparent.lua`.** Fixes landing on a bare
  FileManager instead of Bookshelf for the rest of the app session after
  reading manga in Rakuyomi. Root cause traced via a crash log — not
  actually a crash: core KOReader's `ReaderUI:doShowReader` closes any
  live `FileManager` instance before opening a new reader, and Rakuyomi
  chains chapters that way (each chapter = a fresh `showReader` call) —
  force-closing Bookshelf's parked overlay on the very first chapter
  transition, which breaks the `_isShowing()` tracking Bookshelf's own
  re-show logic depends on for the rest of the session. Hooks Rakuyomi's
  `LibraryView:onClose` (the true "left Rakuyomi" moment) and re-shows
  Bookshelf if "Start with" is set to it and it isn't currently parked.
