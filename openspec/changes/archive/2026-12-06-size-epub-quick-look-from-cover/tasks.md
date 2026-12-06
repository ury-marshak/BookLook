# Tasks

The completed fixed-envelope work and its measurements are the baseline for the screen-aware sizing work below. See `verification.md`; it does not establish the behavior of the revised build.

## 1. Cover metadata and fixed-envelope baseline

- [x] 1.1 Implement bounded, package-local cover dimension inspection using existing cover selection. Add fixtures for EPUB 2 and 3, raster orientation, and SVG intrinsic size or `viewBox`; verify that missing, malformed, over-limit, unsupported, external, and XHTML cover targets fall back without decoding pixels, opening linked resources, or changing the spine.
- [x] 1.2 Calculate initial content size from the displayed cover ratio and the sidebar and margin allowances. Unit-test portrait, square, landscape, and extreme ratios; check that valid artwork keeps its ratio after subtracting chrome and that unsuitable geometry returns the unchanged 685 × 720 point fallback.

## 2. Quick Look preparation

- [x] 2.1 Integrate a single, bounded initial sizing lookup with normal EPUB startup, keeping the cover read independent of foreground staging and rendering. Test a prompt result, unavailable data, deadline and late result, cancellation and dismissal, and rapid EPUB/DjVu replacement. Verify one final size choice per current preparation, continued reading after timeout, host-owned resize, and the same opening spine position even when the declared cover is not the first item. Update `README.md` to describe the heuristic and fallback.

## 3. Signed fixed-envelope baseline

- [x] 3.1 Regenerate, run the full test suite and verify the clean signed fixed-envelope candidate. Compare cold preparation and first-reading-pixel timing with the old fixed-hint build on the same inputs, inspect signed sample snapshots, and verify unchanged standalone sizing and placeholder thumbnails. Keep the installation, smoke, and actual Finder observations in `verification.md` as baseline evidence.

## 4. Shared screen-aware sizing

- [x] 4.1 Implement the shared aspect-fit calculation for EPUB and DjVu. Add deterministic geometry tests for the 90% outer height target and toolbar allowance, wide/portrait/square and rotated inputs, each format’s chrome, width and usable-screen bounds, small displays, extremes, and invalid or absent screen geometry. Verify the display-scaled portrait EPUB fallback and unchanged fixed policies when screen geometry is unavailable.
- [x] 4.2 Capture the display estimate once in the Quick Look adapter and connect both metadata paths to the shared sizing calculation. Test screen selection and fallback through injected geometry, one preference for the current file, late and unavailable metadata, no change on user resize or file navigation within a book, and stale results during EPUB/DjVu replacement. Preserve standalone sizing, the 250 ms deadline, and normal reading without cover or first-page metadata. Update `README.md`.

## 5. Signed integration and Finder verification

- [x] 5.1 Run the full build/test loop and verify the clean signed bundle. Inspect signed EPUB and DjVu first/middle/far/last snapshots. Compare cold opening and first verified pixels, routine and large viewport footprints, and separate Retina transients to the fixed-envelope baseline; investigate regressions before replacing the installed app.
- [x] 5.2 Install the whole signed app, confirm preview-only registration, and run the `qlmanage` smoke check. In Finder, compare portrait, landscape, and fallback EPUBs and portrait, landscape, and rotated DjVu files. Record the display, requested and observed dimensions where available, how much of the opening artwork is visible, and the outcome on a smaller or secondary display when available. Confirm Finder still owns the bounds and keeps manual resize on file switching; distinguish user observations from harness evidence.
