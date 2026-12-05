# Tasks

## 1. Advisory EPUB size

- [x] 1.1 Request the portrait EPUB content size from the Finder-facing adapter at preparation time and clear it for DjVu. Extend the adapter XCTest to verify the portrait reading area after subtracting the sidebar, reuse across formats, and layout following smaller or differently shaped host bounds without reapplying the hint. Document the advisory behavior in `README.md`.

## 2. Signed build and Finder comparison

- [x] 2.1 Capture a Finder baseline on the currently installed build before replacing it, or record why a matched baseline is unavailable. Regenerate, run the full test suite, verify the clean signed build, and inspect signed snapshots for the local EPUB and DjVu samples. Install the whole bundle, verify preview-only PlugInKit registration, and exercise `qlmanage` as a smoke check.

## 3. First-page DjVu size and final verification

- [x] 3.1 Calculate the DjVu content hint from validated, display-oriented first-page dimensions plus the shared reader geometry. Test portrait, landscape, quarter-turn rotation, and invalid or extreme dimensions; verify the actual page keeps its aspect ratio.
- [x] 3.2 Share the sandboxed first-page metadata with reader startup, bound the wait at preparation, and apply only the current file’s hint. Test metadata reuse without raster work for sizing, unavailable or delayed metadata, normal reader startup after fallback, host-owned resize, navigation to a differently shaped page, and no stale hint after close or replacement in either format direction. Document the two advisory hints in `README.md`.
- [x] 3.3 Run the full build and test suite, verify the clean signed bundle, inspect signed EPUB and DjVu sample snapshots, and measure cold DjVu preparation and first visible pixels with and without the hint. Install the verified app, confirm preview-only PlugInKit registration, and smoke-test both formats with `qlmanage`.
- [x] 3.4 Compare actual Finder fresh opens and manual resize/reopen for an illustrated EPUB and portrait and landscape DjVu first pages, including a rotated fixture. Navigate to a differently shaped DjVu page without changing the panel size. Record requested and actual bounds where available, OS and display, host behavior, and whether the EPUB cover looks better. Keep Finder observations distinct from tests and record any missing evidence.
