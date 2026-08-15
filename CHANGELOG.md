# Changelog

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
