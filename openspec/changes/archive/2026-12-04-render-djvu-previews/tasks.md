# Tasks

## 1. Decoder integration gate

- [x] 1.1 Verify and pin DjVuLibre source and required static dependencies in a local SwiftPM package wired via `project.yml`. Document provenance, license, Darwin configuration, and any patches. Build `BookLookKit` for arm64 with deployment target macOS 15 and inspect `otool -L` to rule out any Homebrew or standalone decoder dylib.
- [x] 1.2 Complete the C shim and bounded, seekable input from only the selected file. Test a standalone page, bundled pages with shared dictionaries, a legacy JPEG-layer page, a cold far-page read in a large generated input, and an indirect index whose sibling exists and is readable but must not be opened. Verify bounded resource reads; do not fall back to whole-file buffering or path opens.
- [x] 1.3 Package the sandboxed XPC supervisor and disposable decoder worker for the preview extension and host. Move production static codec linkage out of `BookLookKit` and into the worker. Exercise descriptor-only handoff and worker reaping with the signed build; verify nested signatures, deployment target, and that only the decoder worker links the codec.
- [x] 1.4 Implement the decoder message pump, bounded IPC, cache and job limits, deadline, and cancellation cleanup. Exercise truncated input, invalid dimensions, rapid replacement or closure, late results, and no overlapping workers during replacement.
- [x] 1.5 Enforce the 512 MiB default worker memory budget using a process metric verified under the packaged sandbox. Test that the 4,200 × 4,200 JPEG-layer sample can render under the worker budget and that an intentionally over-budget worker is killed and reaped, the same session can render the next page, and an unexplained worker death is not reported as a budget stop.

## 2. DjVu reader

- [x] 2.1 Implement virtualized page geometry with exact page count, a fixed current page index, anchored measurement and resize, and whole-document scrolling. Test mixed sizes and rotation, start and end, and jumping far before intervening dimensions are known.
- [x] 2.2 Implement viewport-priority tile rendering and eviction, fit/reset, pinch and Command zoom, Page Up/Down and Home/End. Test sharp settled zoom, orientation, and bounded live image bytes. Force a memory-budget failure on a numbered page: verify **Page too big** occupies only that page's slot, the position and page count stay stable, revisits do not trigger automatic retries, and another page renders without restarting the preview. Verify unknown failures use the generic page error.
- [x] 2.3 Build the collapsible, appearance-aware sidebar with lazily rendered thumbnails and numbered rows. Test browse-without-jump, click-to-jump before an image is ready, scroll-driven selection, and preserving the reading anchor when showing/hiding the sidebar.
- [x] 2.4 Add bounded, page-local text extraction, selection highlighting, and Copy. Use generated fixtures to verify alignment after rotation and zoom, Unicode and reading order, and unobtrusive behavior on image-only pages.

## 3. Host and Quick Look integration

- [x] 3.1 Route both hosts via the same format selector and replace/detach controllers safely in Quick Look. Add the imported DjVu type fallback and existing preview extension claim, update setup instructions, and test `.djvu`/`.djv`, preserved EPUB handling, resizing, and preview replacement across formats. Verify no thumbnail extension or broader preview file permissions are added.
- [x] 3.2 Wire `--open`, `--page-count`, and `--snapshot` to the shared DjVu reader. Test exact count, first/middle/far/last snapshots, unavailable and out-of-range targets, timeout, and unwritable output. Verify a memory-budget stop produces a specific nonzero diagnostic and no PNG, and capture separate preview, supervisor and decoder memory measurements. Confirm EPUB estimates and the local placeholder `--thumbnail` are unchanged; document commands and fixtures in `README.md`.

## 4. Phase verification

- [x] 4.1 Regenerate, build, and run the full test suite. Inspect signed-harness PNGs for all local samples. Traverse the bundled 544-page sample end to end on repeated passes and exercise a substantially larger generated input, cold jumps, zoom and sidebar work, and rapid replacement. Record component counts and per-process measurements in `roadmap.md` against the 100 MiB preview target and the separate 512 MiB worker budget.
- [x] 4.2 Install and open the signed host, verify only the preview extension registers, and try `qlmanage`. Verify `.djvu` and `.djv` type resolution on the development Mac. Ask the user to check navigation, sidebar, zoom, Copy, and page-local recovery in Finder using an over-budget fixture. Record actual Finder results separately from the harness and note competing registrations and any unverified runtime checks, including macOS 15.

  **Cancelled by user:** Repeat type-resolution testing on a Mac without DjView or another DjVu type exporter. The imported fallback remains in the app; that configuration was not verified.
