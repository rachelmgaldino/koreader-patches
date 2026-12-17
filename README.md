# koreader-patches

A personal collection of [KOReader](https://github.com/koreader/koreader) user patches — small Lua files that monkeypatch KOReader itself or one of its third-party plugins at runtime, without editing any plugin's own source.

## Installation

Copy whichever `.lua` file(s) you want into your KOReader settings directory under `patches/`, e.g.:

```
koreader/patches/2-bookshelf-add-to-tbr.lua
```

The `2-` prefix controls *when* a patch runs during startup (see KOReader's own ["User patches"](https://github.com/koreader/koreader/wiki/User-patches) wiki page for the numbering scheme — `0` = early-once, `1` = early, `2` = late/after the UI is ready, `8`/`9` = before/on exit). All patches here use `2-`, since they all reach into an already-initialized plugin or UI class.

A patch renamed with a trailing `.disabled` (e.g. `2-bookshelf-faded-finished.lua.disabled`) is kept in the repo for reference but not active — rename it back (drop the `.disabled`) to re-enable it.

## Patches

| File | Targets | What it does |
|---|---|---|
| `2-bookshelf-add-to-tbr.lua` | [bookshelf](https://github.com/AndyHazz/bookshelf.koplugin) | Adds an "Add to TBR" / "Remove from TBR" action for the "To Be Read" collection, plus a cover badge for books in it. The action is registered through core KOReader's `FileManager:addFileDialogButtons`, so it shows as a card in bookshelf's book popup and in KOReader's own long-press menu, independent of bookshelf's layout. |
| `2-bookshelf-on-hold-badge.lua` | bookshelf | Replaces the on-hold pause badge's rendering. |
| `2-bookshelf-on-hold-stripes.lua` | bookshelf | Diagonal-hatch stripe overlay for on-hold book covers, instead of the plugin's full fade — keeps on-hold and finished books visually distinct. Covers only: on spine shelves, on-hold books keep bookshelf's own fade. |
| `2-bookshelf-faded-finished.lua.disabled` | bookshelf | Gave finished books the same faded/recessed treatment as on-hold books. **Disabled** — bookshelf shipped this natively as a "Fade finished books" setting, so the patch is redundant. |
| `2-tbr-finish-prompt.lua` | core (`ReaderStatus`) | Prompts to remove a book from the TBR collection when you finish reading it. |
| `2-opening-title-author.lua` | core (`ReaderUI`) | Replaces the raw-filename "Opening file..." message with a styled Title/Author/Series card, matching bookshelf's book-cover aesthetic. |
| `2-bookends-epub-only.lua.disabled` | [bookends](https://github.com/AndyHazz/bookends.koplugin) | Forces Bookends off for non-EPUB documents (in-memory only — doesn't touch the saved toggle), so it no longer needs manual toggling per-CBZ. **Disabled 2026-12-16**: Bookends 5.31.0 does this natively ("Auto preset by file type", with a CBZ rule set to Hidden). The native rule also survives waking from sleep: Bookends re-reads its saved toggle whenever it schedules a repaint, which undid this patch's in-memory override. |
| `2-metafileextract-custom-pattern.lua` | [metafileextract](https://github.com/rafaelmeirim/metafileextract.koplugin) | Custom filename-parsing pattern. |
| `2-rakuyomi-logger-error-fix.lua.disabled` | [rakuyomi](https://github.com/tachibana-shin/rakuyomi) | Fixed a real crash: `logger.error` (doesn't exist in KOReader's logger module) was called instead of `logger.err` in five job files, crashing the whole app on any network hiccup during a background job. **Disabled 2026-09-04** — rakuyomi fixed the typo upstream; as of v1.41.5 there are zero `logger.error(` calls left in the plugin (was five), so the alias has nothing to catch. |
| `2-rakuyomi-oauth-size-fix.lua.disabled` | rakuyomi | Fixed a crash on the native tracking OAuth sign-in screen: `OAuthFlowView.lua` read `Size.span.vertical_small`, which doesn't exist in KOReader's `size.lua`, and a debug build's strict `__index` throws rather than returning `nil` — so tapping "Sign in" on any tracking service took the whole app down. The patch added the missing constant before anything could read it. **Disabled 2026-09-04** — fixed upstream instead: [PR #295](https://github.com/tachibana-shin/rakuyomi/pull/295), my first open-source contribution, was merged by the maintainer on 2026-08-18 (closing [issue #294](https://github.com/tachibana-shin/rakuyomi/issues/294)) and ships in v1.41.5, which now uses `Size.span.vertical_default` directly. |
| `2-rakuyomi-show-source.lua` | rakuyomi | Shows the manga's source in Library/Search results, in both grid and base view modes. |
| `2-rakuyomi-repeat-last-search.lua` | rakuyomi | Remembers your last manga search and pre-fills it next time; adds a Clear button. |
| `2-rakuyomi-shorten-timeout.lua` | rakuyomi | Shortens the default backend request timeout from ~60s to 10s, so a stuck request fails fast instead of freezing the reader for up to a minute. |
| `2-rakuyomi-keep-read-chapters.lua` | rakuyomi | Deletes read chapters as you read, but keeps the last N (a "Keep last read chapters" setting under "Preload chapters on reader open", default 1, 0 = off), so swiping back into the previous chapter still lands on its last page. Rakuyomi's own "Delete downloads after marking as read" deletes the chapter, and the sidecar holding your page, the moment it is marked read; keep that setting off when using this patch. Read chapters skipped by jumping around the chapter list are left for rakuyomi's Cleaner. |
| `2-hardcoverapp-mark-reading-prompt.lua` | [hardcoverapp](https://github.com/Billiam/hardcoverapp.koplugin) | After N pages (default 10, adjustable via a spinner added to hardcoverapp's own Settings) of a book, checks its Hardcover status: prompts to mark it Currently Reading if linked but not already, or to link *and* mark it if not linked at all. |
| `2-hardcoverapp-sync-rating.lua` | core (`BookStatusWidget`) + hardcoverapp | Syncs a book's star rating to Hardcover the moment it's set — hardcoverapp's own automatic sync only ever looks at read *status*, never the rating sitting right next to it in the same sidecar data. Also dedupes the end-of-book notification down to one. |
| `2-hardcoverapp-safe-pagemap.lua` | hardcoverapp | Makes Hardcover's page-number mapping crash-proof: `PageMapper:usePageMap` and `cachePageMap` use KOReader's page map without checking it exists, so a missing one raised a Lua error during sync. Same logic with checks; anything missing means "no page map", and Hardcover uses the plain page number. |

## Conventions

- Every patch wraps the code it touches in `pcall`, so a bug in one patch can't take down the rest of KOReader's startup.
- Patches that reach into a *third-party plugin's* internal modules add that plugin's directory to `package.path` themselves (with a retry a couple seconds later, in case the patch runs before the plugin has loaded) rather than assuming it's already resolvable — third-party plugins aren't guaranteed to be on `package.path` yet when a `2-` patch first runs.
- Where a patch reaches into a plugin whose class isn't safely `require`-able by name (e.g. its entry file is `main.lua`, a name every other plugin also uses), it grabs the class via `getmetatable()` on a live instance instead of requiring it directly.
