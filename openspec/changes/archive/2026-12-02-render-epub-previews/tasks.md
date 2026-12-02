# Tasks

## 1. Package loading

- [x] 1.1 Add ZIPFoundation and a macOS BookLookKit test target in `project.yml`; verify `xcodegen generate`, the BookLook build, and the test scheme without Homebrew runtime libraries.
- [x] 1.2 Add lazy ZIP and directory resource sources. Test that reads stay inside the selected package, escaped paths and symlinks are rejected, unrelated entries are not read, and cancellation stops in-flight decompression.
- [x] 1.3 Parse container and OPF metadata, spine, EPUB 2 NCX, EPUB 3 nav, and cover references. Land generated fixtures that verify equivalent ZIP and directory behavior, hierarchical fragment targets, missing TOC, and package errors.

## 2. Shared view and resource policy

- [x] 2.1 Build the shared reader controller and `epub-res` browser session, then wire it into the Quick Look adapter. Use a minimal signed preview and harness smoke test to prove custom-scheme chapter rendering, relative resource resolution, frame measurement, and snapshot support; verify that a late callback from a dismissed or replaced preview cannot install stale content.
- [x] 2.2 Add inert chapter rendering, local resource and navigation policy, and a trusted-shell-only bridge. Test with generated fixtures that scripts and event handlers stay inert, external subresources and links are blocked, and legitimate styles, images, fonts and internal fragments still work. Check the sandboxed app as well as isolated policy tests.
- [x] 2.3 Route read and WebKit failures to a visible error state; verify that the generated broken book shows an actionable error and that a subsequent valid book opens in the same preview process.

## 3. Windowing and reading controls

- [x] 3.1 Implement the height index, logical anchor, viewport-driven window and eviction, plus bounded chapter and resource loading. Test offset lookup, correction and eviction above the viewport, long single-spine items, and distant jumps that do not load intervening sections. Verify that late images and viewport reflow preserve position.
- [x] 3.2 Add the always-visible left sidebar with mode icons at the top, a scrollable TOC or thumbnail list, and an estimated page indicator pinned at the bottom. Leave the reading pane full-height. Verify layout on resize, forward and backward jumps to loaded and unloaded fragments, scrollbar jumps, and consistent first and last page indicators, including when the TOC is absent.
- [x] 3.3 Add the Page Thumbnails mode with reusable rows, numbered placeholders, and a bounded low-resolution preview queue and cache, including a temporary disk cache scoped to the active preview. Test that browsing distant rows does not load pages, selecting a placeholder jumps and later displays a thumbnail, the marked row tracks the current page, and reflow or row reuse never shows a stale image. Verify disk cache reuse after memory eviction, limits, isolation, and cleanup.
- [x] 3.4 Add pinch and Command-Plus/Minus/Zero zoom, document-navigation keys, responsive light/dark styling, selection and copy, and plain Up/Down stepping when the host delivers events to the focused thumbnail list. Verify focus entry and exit, document boundaries, and stepping across a chapter boundary in the harness. Verify that zoom and resize preserve position and that the reader leaves unhandled Quick Look keys alone.

## 4. Harness and installed acceptance

- [x] 4.1 Use the reader in `--open` and use its default-layout page mapping and readiness signal for `--snapshot`. Test first, middle, last and far-jump PNG captures, page bounds, bad input, unwritable output, render timeout, and unchanged thumbnail output. Update `README.md` with estimate semantics, sandbox path setup, test commands, and interpreting native versus WebKit memory measurements.
- [x] 4.2 Run the project build/test loop. Inspect first, middle, last and far-jump PNGs for both local books and the generated EPUB 3/directory coverage; check Finder thumbnails at 16, 128 and 512 px. Traverse the largest local EPUB and a generated EPUB with hundreds of spine entries end to end and scroll the Page Thumbnails list independently. Record native peak memory against the approximately 100 MiB preview budget, associated WebKit footprints over repeated passes, and bounds for the active window, thumbnail work, and image cache. Confirm peak usage does not grow with the number of sections visited.
- [x] 4.3 Install and launch the signed app, verify registration, reset Quick Look, and try `qlmanage -p` as a best-effort check. Confirm Finder rendering, TOC and thumbnail jumps, placeholder-to-thumbnail updates, zoom and selection/copy. Test directory dispatch where macOS selects BookLook and verify the unpacked book through the harness regardless. Record Phase 1 evidence in `roadmap.md` and stop before Phase 2.

## Follow-up (outside Phase 1)

- Investigate Finder forwarding plain Up/Down to the focused Page Thumbnails list; see `roadmap.md`.

## Workflow follow-up

- Land the `bootstrap-quick-look-extensions` baseline specs before syncing or archiving this change so the existing-capability deltas have their target requirements.
