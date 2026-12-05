# Verification

Tested on Apple Silicon, macOS 26.5.2. The build targets macOS 15; this is not a macOS 15 runtime test.

## Signed harness

- XcodeGen, all 47 XCTest cases, clean Debug build, and `codesign --verify --deep --strict` passed. The full suite caught an End-key race during reflow: End now resolves the last row in the live shell rather than using the last count sent to AppKit. The full suite passed after the fix.
- Twelve signed first/middle/far/last snapshots were inspected: both local EPUBs (49 and 241 estimated pages) and the 544-page DjVu. Host snapshot peak was at most 53.3 MiB. Image sheet: `build/epub-thumbnails/sample-snapshots/contact.png`.
- `Tests/Fixtures/check_epub_thumbnail_probe.py <signed BookLook.app> <new output directory> --sidebar` ran three fresh LaunchServices instances for each of baseline, regular browsing, and resize/zoom. The 320-section synthetic EPUB estimated 488 pages at the initial layout. Baseline uses the same reader and sidebar size with background scheduling disabled; it is not an earlier build. The regular run browsed thirds of the sidebar and returned, rapidly replaced visible demand, and replaced the book. The resize run additionally changed the 800 × 560 point window to 1440 × 900 and zoomed to 125%. The harness checked pixel colors on first paint and replacement, and the live bounds and mounts stayed the same during sidebar-only browsing. Logs and PID ledgers: `build/epub-thumbnails/sidebar-perf/`.

| Milestone | Measured time |
| --- | ---: |
| First verified reading pixels, baseline | 221–242 ms |
| First verified reading pixels, regular browsing | 216–233 ms |
| First thumbnail, regular browsing | 414–436 ms after open |
| All four initial visible rows, regular browsing | 740–779 ms after open |
| Four visible rows at an uncached distant location | 429–519 ms after the sidebar move |
| All seven visible rows after resize and zoom | 899–909 ms |

Each regular run started 24 renders, published 20 and cancelled four. Each resize run started 34, published 30 and cancelled four. Returning to the initial rows reused cached images. Separate test coverage asserts disk reuse after eviction and rejects late layouts/previews, not just dimensions or capture success.

### Process footprint

Ranges below are the largest individual process lifetime physical peaks per attributed role in each run, not totals or an OS limit. WebKit PIDs were attributed using the fresh BookLook resource coalition. Resize/zoom includes the transient increase and is not compared as though it used the regular viewport size.

| Run | BookLook | WebContent | Networking | GPU |
| --- | ---: | ---: | ---: | ---: |
| 800 × 560 baseline | 33.38–33.88 MiB | 45.58–45.80 MiB | 5.33–5.41 MiB | 136.17–137.64 MiB |
| 800 × 560 browsing | 36.67–37.16 MiB | 45.64–45.83 MiB | 5.47–5.64 MiB | 141.28–141.77 MiB |
| Resize and zoom | 48.59–48.75 MiB | 80.89–81.05 MiB | 5.50–5.70 MiB | 144.64–147.24 MiB |

The BookLook process stayed under the 100 MiB development target. The WebKit GPU ledger already exceeded 100 MiB in the disabled baseline; these separate ledgers do not measure total or deduplicated system memory. The signed offscreen results do not establish Finder performance or appearance.

## Installed Quick Look smoke and Finder check

- Installed the verified bundle at `~/Applications/BookLook.app` and launched it. PlugInKit showed `local.booklook.preview` at the installed path, and found no `local.booklook.thumbnail` registration. Reset Quick Look and its cache. Rollback bundle: `~/Applications/.booklook-epub-thumbnails.4WxYC8z6/previous.bundle`.
- `qlmanage -p` opened The Yellow Peril using installed `BookLookPreview` PID 28074. The log showed the live reader and the independent thumbnail WebKit surface. During the smoke run the extension wrote five new thumbnail PNGs; inspected crops include the cover, adjacent illustrations and text. This proves published thumbnail pixels in the CLI-triggered extension, not Finder UI behavior. Stopped `qlmanage` after seven seconds. Evidence: `build/epub-thumbnails/{registration.log,qlmanage.log,extension-loading.log,extension-pixels.png}`.
- Finder feedback on *Bad Girls*: the user reported that scrolling the sidebar and filling the newly visible rows worked. The screenshots show the cover split across rows 1 and 2 and the next illustration continuing into row 3, consistent with viewport-sized crops. Click-to-jump was verified in the harness but not explicitly confirmed in Finder. The user chose to close this change and plan the initial panel size separately; this does not establish that a taller panel will resolve the cropping.
