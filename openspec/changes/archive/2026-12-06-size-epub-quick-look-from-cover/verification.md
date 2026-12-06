# Verification

## Adapter and signed harness

macOS 26.5.2 (25F84), Apple Silicon; macOS 15.0 is the deployment floor, not a runtime result. XcodeGen and the full suite passed (61 tests; `build/epub-cover-size/full-tests.log`). The clean Debug build with `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` passed `codesign --verify --deep --strict`. Both signed nested DjVu workers were verified; the signed host counted 544 pages in two disposable processes (`worker-check.log`).

The EPUB cover probe reuses the reader’s validated ZIP entry and opens a separate seek handle only for that entry, checking file identity before and after. It skips the hint if the archive was replaced, cannot be bound to the same file, or would need to rescan beyond the ZIP comment window; it does not rebuild the ZIP index or hold the reader’s ZIP lock. Tests cover archive replacement, an otherwise readable ZIP with a distant footer, invalid explicit SVG lengths even with a `viewBox`, CSS ambiguity, delivery of a late result to the main actor after cancellation, continued reading after timeout, and host-owned resize. The initial spine position is verified with an unreferenced cover asset.

### Cold process comparison

Compared the fixed-size implementation (`eee46a4`) and final candidate in identical signed offscreen hosts, each launched as a fresh process. The hosts supply identical bounds (595 × 560 pt reader after the sidebar); the harness measured the first snapshot that matched the expected red pixels in the first spine item, not Finder presentation. The final comparison ran 12 pairs per case in alternating order (`build/epub-cover-size/timings.tsv`); two earlier runs are retained as `timings-first.tsv` and `timings-repeat-before-hardening.tsv`.

| Input | Preference, fixed → candidate | Preparation median | First verified pixels median |
| --- | --- | --- | --- |
| EPUB with separately declared 1600 × 900 cover | 685 × 720 → 1000 × 443.4 pt | 15.4 → 31.0 ms | 226.6 → 243.6 ms |
| Same opening content, no declared cover | 685 × 720 → 685 × 720 pt | 15.4 → 26.5 ms | 228.0 → 221.1 ms |

The final median paired preparation cost was 16.0 ms for the declared cover case and 11.4 ms for the fallback; no 250 ms wait on absent metadata. The declared case showed a slower unpaired median first-pixel time but a −4.8 ms median within matched pairs. Earlier batches’ paired medians ranged from +4.5 ms to −25.5 ms; the fallback varied between −5.1 ms and +13.4 ms across all three batches. Variability did not show a consistent first-pixel regression. These are fresh processes, not flushed disk caches.

Inspected 12 signed harness snapshots (first, middle, far, last) for both EPUB samples and the 544-page DjVu in `build/epub-cover-size/snapshots/contact.png`. Page counts (49, 241, 544) and first snapshot size (1600 × 1120 px) matched the baseline. The standalone `--thumbnail` placeholder matched byte-for-byte for all three files. Snapshot native peak was 56.7 MiB. Offscreen snapshots keep their existing framing; artwork can cross the viewport boundary.

## Installed Quick Look smoke and Finder handoff

Installed the entire signed build at `~/Applications/BookLook.app`. The previous signed app is preserved at `~/Applications/.booklook-cover-size.DlG7X2s7/previous.bundle`. PlugInKit selected `local.booklook.preview` from the installed app (UUID `6C79EAE6-88D6-4B85-B82D-AC5C37BEAA1B`); `local.booklook.thumbnail` had no matches. Both Quick Look reset commands succeeded.

`qlmanage -p` exercised the three synthetic EPUB fixtures and the DjVu sample. `build/epub-cover-size/extension-smoke.log` records all four requests reaching the installed preview, EPUB foreground and thumbnail WebKit loads, and completed raster workers in the nested DjVu service. The CLI smoke test does not establish Finder’s panel size or whether the cover looks better.

### Actual Finder observations

The user tested the three fixtures in `build/epub-cover-size/Finder/`. `Landscape cover.epub` opened in landscape; `Portrait cover.epub` and `Same landscape art - no cover metadata.epub` opened in portrait. The landscape pair has identical opening artwork, so the different panel shape shows the effect of the declared cover metadata.

After opening with Space and before manually resizing, switching files with Up/Down used each file’s own initial orientation. After even a slight manual resize, Finder kept the resized window dimensions when switching files. This is consistent with Finder honoring the initial preferences until the user supplies a size; no exact dimensions or persistence after closing the panel were reported.

Keep this behavior for now. The user observed that it appears consistent with the standard PDF Quick Look preview. BookLook continues to offer a fresh size hint for each file without overriding Finder’s manually resized panel.

Whether more opening artwork was visible in the landscape panel has not yet been reported. This is separate from confirming the size hint; BookLook does not guarantee a full cover fit. Accessibility and Screen Recording were denied for desktop automation, so the observations above are from the user’s Finder test, not the CLI or harness.

## Screen-aware EPUB and DjVu candidate

XcodeGen, 66 XCTest cases and the clean signed build passed (`build/screen-sizing/{full-tests,signed-build}.log`). `codesign --verify --deep --strict` passed; the signed worker check verified the nested sandbox and counted 544 pages in two reaped workers. Inspected 12 signed first/middle/far/last snapshots (`build/screen-sizing/snapshots/contact.png`); the actual fixed-envelope app and candidate produced the same page counts, snapshot dimensions and byte-identical standalone placeholder thumbnails. Highest snapshot native peak was 54.1 MiB.

### Signed A/B on a 1728 × 1117 point Retina display (2×)

`build/screen-sizing/results.tsv` holds 54 fresh offscreen runs. The same signed adapter and reader use either the retained fixed policy (injected absent screen geometry) or actual AppKit screen geometry. This controls for unrelated build and renderer changes; it does not measure Finder presentation. Each first-pixel time requires red pixels from the opening reading content (not a ready message). At the matched 800 × 560 pt viewport, six pairs per case gave these medians and per-arm native lifetime footprint maxima:

| Fixture | Preparation, fixed → screen | First verified pixels, fixed → screen | Native peak, fixed → screen |
| --- | ---: | ---: | ---: |
| Portrait EPUB, declared cover | 28.5 → 24.9 ms | 209.2 → 228.4 ms | 27.6 → 26.6 MiB |
| EPUB fallback | 24.2 → 24.2 ms | 215.5 → 211.7 ms | 26.7 → 26.7 MiB |
| Portrait DjVu | 62.1 → 63.1 ms | 99.6 → 100.8 ms | 50.0 → 49.9 MiB |

Median paired first-pixel differences were +13.7, +0.7 and +0.2 ms. In three pairs per case at each hint-sized viewport, the declared EPUB instead showed −20.8 ms, the fallback EPUB −12.1 ms, and DjVu +14.4 ms. This small synthetic comparison does not establish a repeatable EPUB slowdown. The measured DjVu opening increase is for a larger 764 × 965 pt viewport versus 639 × 778, not more metadata work; both arms keep the same deadline. One independent fixed-policy resize-control run hit that bound and issued no DjVu hint; reading still opened.

The largest native footprint before resizing was 27.0 MiB for EPUB and 72.7 MiB for DjVu at the screen-aware sizes (DjVu fixed opening 52.5 MiB). A resize to 1440 × 900 pt at 2× with the harness also capturing a full DjVu bitmap reached 107.8 → 127.4 MiB lifetime peaks. In a matched three-pair control removing only the full-viewport bitmap, the peaks fell to 87.6 → 107.9 MiB; after 900 ms, maxima were 50.8 → 50.9 MiB (`build/screen-sizing/resize-control.tsv`). Both controls still waited for the resized viewport’s tiles. The larger initial surface raises transient headroom even without the extra bitmap, but this was not sustained past the resize and the routine peaks were within the 100 MiB development target. These are offscreen BookLook process figures, not WebKit GPU/content or Finder footprints, and the test does not identify the allocation owner or imply a macOS memory limit. No memory policy was changed.

The production signed harness traversed the 544-page book in both directions and cold-jumped to page 1800 of an 1801-page bundle (`traversal.log`), with 88.6 MiB peak native footprint and 11.3 MiB peak retained raster. In the separate full-size 2× fast zoom/pan regression, both the actual fixed-envelope and candidate signed apps passed the functional assertions and retained 5,913,600 B of raster, but both exited nonzero for the 100 MiB native threshold: 127.1 versus 125.6 MiB lifetime peak in the paired run (`high-{fixed,new}.log`). This preceded the new initial sizing and also occurs with no Quick Look preference applied, so it is not used as the routine opening measurement.

### Installed screen-aware candidate and Finder handoff

Installed the entire signed bundle at `~/Applications/BookLook.app`, preserving the previous build at `~/Applications/.booklook-screen-size.orE6ZwrZ/previous.bundle`. PlugInKit selected the new `local.booklook.preview` UUID `CD34571E-4E6E-41D6-9016-00B72EF02D4C`; no `local.booklook.thumbnail` registration. Both Quick Look reset commands succeeded. Bounded `qlmanage -p` runs reached the selected preview extension on all six fixtures and the 544-page sample; `build/screen-sizing/extension-smoke.log` records successful EPUB WebKit loads and DjVu work in the service nested in the installed extension.

The signed adapter gave these content preferences on the 1728 × 1117 pt display; the nominal outer estimate adds 40 pt, and Finder need not use either number:

| Fixtures in `build/screen-sizing/Finder/` | Requested content size (pt) |
| --- | ---: |
| `Portrait cover.epub` | 813.7 × 965.3 |
| `Landscape cover.epub` | 1696.0 × 803.6 |
| `Same landscape art - no cover metadata.epub` | 848.5 × 965.3 |
| `Portrait first.djvu`, `Rotated first.djvu` | 703.4 × 965.3 |
| `Landscape first.djvu` | 1671.2 × 965.3 |

The two DjVu requests that missed the deadline during one earlier probe run correctly submitted no preference; the immediate repeat returned all three dimensions (`finder-fixture-hints.tsv`, `finder-djvu-hints-repeat.tsv`). Finder observations on the installed candidate are pending. Accessibility and Screen Recording are denied for desktop automation. Test fresh opens and visible artwork first, then resize and switch files to check that Finder keeps the manually chosen bounds. If available, repeat one portrait open on a smaller or secondary display.

Initial Finder feedback on `Landscape cover.epub`: the screenshot shows the whole 16:9 opening artwork, but the panel spans almost the entire display while the artwork and text remain centered in a much narrower column. The fixture’s image is authored at 100% width, but the EPUB reader limits chapter bodies to `49rem`; the Quick Look size calculation accounts for padding but not that width cap. This is observed on the screen-aware build, not the old fixed envelope. The sizing issue remains open; the screenshot provides no new result for the other fixtures.

### EPUB chapter-width follow-up

Screen-aware EPUB sizing now uses the same chapter width constant as the renderer (`49rem`, nominally 784 pt at default zoom), plus the 205 pt sidebar, without changing the layout itself. The signed adapter now requests 989.0 × 437.7 pt for `Landscape cover.epub`, down from 1696.0 × 803.6 pt. The portrait and fallback EPUB hints and all three DjVu hints matched the earlier signed probe when metadata arrived in time (`build/epub-width-cap/{hints,djvu-hints-repeat}.tsv`). The no-display fixed policy is unchanged.

All 67 tests passed, and the refreshed 12-image signed snapshot contact sheet was pixel-identical to the previous one (`build/epub-width-cap/`). Installed and verified the whole signed app; PlugInKit selected `647A06D3-DB5B-4617-8439-6E6C6A858AA6` for `local.booklook.preview`, with no file-thumbnail provider. Both cache resets succeeded, and `qlmanage` reached the new extension for all six fixtures. Rollback: `~/Applications/.booklook-epub-width.1g0oP8zO/previous.bundle`. Finder visual verification of the corrected landscape EPUB remains pending.

### Local typography trial (separate from sizing acceptance)

The user asked to try a 20 px EPUB root font instead of the previous nominal 16 px. The trial keeps the same 784 px maximum chapter width at default zoom (now `39.2rem`) and the same initial size hints, so the larger type can be assessed independently. It keeps the authored relative typography and does not change DjVu. Chapter and sidebar slice rendering share the same style.

All 67 tests passed, including the rendered 20 px font and 784 px column after Command-Zero. Inspected 12 signed snapshots and the same-text comparison in `build/epub-type-20/snapshots/fixture-text-comparison.png`. Installed signed preview UUID `73C50E35-F68E-4C0C-AD38-3504D9D718DA`; `qlmanage` reached both readers. The previous 16 px build is preserved at `~/Applications/.booklook-epub-type.9CjjIMLu/previous.bundle`. This is not a new sizing requirement.

Finder feedback on *Weird Tales*: the 20 px type was much better. The same test exposed a separate EPUB rendering bug: the source contained curly quotes, apostrophes and other Unicode characters, but Foundation’s HTML tidy step misdecoded UTF-8 XHTML without an encoding declaration. The fix explicitly marks validated UTF-8 XHTML before tidying; it keeps explicit XML encodings and the existing content policy. No change to the type size or sizing hints.

The two Unicode regression tests failed before the fix; all 70 tests passed afterward, including selection of exact text in WebKit, preservation of explicit legacy encoding, and Unicode through a staged chapter. A signed before/after rendering of the reported paragraph, with the book’s original CSS and fonts, shows the restored quotes (`build/epub-unicode/snapshots/dialogue.png`, fixed version below). Inspected signed first/middle/far/last snapshots for the three local samples and the reported EPUB. Installed signed preview UUID `2C3A20B2-6F55-4A50-80FC-2D9026819D12`; `qlmanage` exercised an unchanged working copy of the reported EPUB and a DjVu fixture. Finder recheck of the punctuation and final sizing acceptance remain separate.

### Typography CSS correction

Restored the closing brace on the shared chapter `:root` rule. The regression asks WebKit to parse the generated stylesheet and checks that `:root` and `body` are separate top-level rules. It failed before the fix and passed after it, along with all 70 tests. The rendered default remains 20 px with a 784 px chapter cap; the stylesheet does not change the font family or weight.

Verified the clean signed app, inspected 12 signed EPUB and DjVu snapshots (`build/epub-css-fix/snapshots/contact.png`), and installed the entire app at `~/Applications/BookLook.app`. PlugInKit selected preview UUID `7C7E0090-35D5-4811-9C9D-8FC062AAAA30` with no thumbnail provider. `qlmanage` reached both readers (`build/epub-css-fix/extension-smoke.log`). The prior bundle is at `~/Applications/.booklook-epub-css.MkCFFgbi/previous.bundle`.

### Final Finder acceptance

On the corrected build, the user confirmed the visual checklist passed: fresh opens of the portrait, landscape, and fallback EPUBs and the portrait, landscape, and rotated DjVu fixtures, plus Finder retaining the manually resized panel when switching files. This is a qualitative user check, separate from the signed adapter and CLI evidence above. No exact panel dimensions, separate artwork-visibility comparison, or optional smaller/secondary-display result was reported.
