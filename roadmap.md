# BookLook implementation roadmap

Read `AGENTS.md` first. Do one phase at a time and stop for review after each.

## Phase 0: Skeleton
- [x] `project.yml` with: host app `BookLook`, shared framework `BookLookKit`, preview
      extension (`com.apple.quicklook.preview`, view-based `QLPreviewingController`),
      thumbnail extension (`com.apple.quicklook.thumbnail`, `QLThumbnailProvider`).
- [x] Entitlements (App Sandbox) and local ad-hoc signing for all targets.
- [x] Both extensions claim `org.idpf.epub-container` and show a placeholder: file name,
      size, "BookLook works".
- [x] Host app: window explaining how to enable the extensions, plus the harness CLI
      (`--open`, `--snapshot`, `--thumbnail`) with peak-memory logging.

**Done when:** it builds from a clean checkout with `xcodegen generate && xcodebuild …`.
`pluginkit` lists both extensions. The harness produces placeholder PNGs. I can see the
placeholder when I press space on an EPUB in Finder.

**Verification:** The signed app is installed in `~/Applications`. Both EPUB samples passed the harness checks (page 1 and 16/128/512 px thumbnails). PlugInKit confirmed the installed preview by extension point and the installed thumbnail by `pluginkit -m -vv -i local.booklook.thumbnail` (SDK `com.apple.quicklook.thumbnail`; the point-only query returned no matches). `qlmanage -p` did not produce a preview. The user confirmed the Finder Quick Look check. No competing EPUB preview extension was found in the PlugInKit preview listing.

## Phase 1: EPUB preview
**Approach**
- The `QLPreviewingController` hosts a `WKWebView`. (A data-based HTML `QLPreviewReply`
  is static and can't do windowed loading.)
- Book resources are served straight from the archive through a `WKURLSchemeHandler`
  (e.g. `epub-res://…`), so chapters and images are read lazily, not extracted up front.
- Unzip with ZIPFoundation (SPM). EPUBs can also be directory packages (that's how
  Apple Books stores imported books), so support both zip files and folders.
- Parse `META-INF/container.xml` → OPF → metadata, manifest, spine, TOC (EPUB3 nav doc
  or EPUB2 NCX). Cover via `properties="cover-image"` (EPUB3) or `<meta name="cover">`
  (EPUB2), with fallbacks.

**Windowing**
- Native code assembles a window of spine items into the page. A small injected script
  reports the scroll position and asks native code (via `WKScriptMessageHandler`) to
  append or prepend chapters and evict distant ones, keeping the scroll position stable.
- Unloaded chapters are placeholders whose height is estimated from byte size and
  corrected once rendered, so the scroll bar covers the whole book.
- Position = (spine index, offset). The page indicator shows an estimated "page N of M",
  computed from content length at the current zoom.

**Interface**
- Always-visible left sidebar with Contents and Page Thumbnails icons at the top and
  the estimated page indicator pinned at the bottom. The book pane uses the full
  preview height. TOC entries jump to their targets; the thumbnail list shows one
  row per estimated page, with “Page N” until a preview is available. Selecting a
  row loads and jumps to that page. Up/Down steps through pages only when delivered
  to the focused thumbnail list.
- Zoom via pinch and ⌘+/−/0 (scales text and reflows). Page Up/Down, Home/End.
- Book CSS kept but normalized: margins, max line width, dark mode.

**Safety**
- Strip the book's own scripts and block external loads, e.g. with a CSP header from
  the scheme handler. Only our injected script runs.
- Grant `com.apple.security.network.client` only to the host and preview extension: a
  sandboxed host probe needed it to start `WKWebView` even for a blank page. This is an
  OS permission, so the reader must independently block external loads and navigation.
- If another installed extension also claims EPUB, find it with
  `pluginkit -m -v -p com.apple.quicklook.preview` and tell me.

**Done when:** every EPUB sample renders correctly at the start, middle and end. TOC jumps
work in both directions. The thumbnail list reaches every estimated page, shows numbered
placeholders without loading distant pages, and handles host-delivered Up/Down only
when focused (verified in the harness). The scroll position stays stable while
chapters load and evict. Memory stays bounded scrolling the largest sample end
to end. The broken sample shows a clean error. Directory-package EPUBs work.

**Verification (macOS 26.5.2):** All 30 XCTest cases passed.
First, middle, far-jump, and final snapshots were inspected for both local EPUBs and
for matching generated EPUB 3 ZIP and directory packages. The malformed book and
invalid harness requests failed with diagnostics. The signed host’s loopback test
served a positive control and received no requests from the EPUB. AppKit tests
verified TOC fragment jumps in both directions, thumbnail browsing without moving
the reading viewport, placeholder-to-image updates after selection, and focused
Up/Down behavior. Phase 0 thumbnail PNGs remained unchanged at 16, 128 and 512 px.
The Quick Look adapter removes fixed preferred-size constraints; a regression test
shrinks and enlarges the host view and checks viewport reflow, page estimates, and
retention of the current spine section. The user confirmed the resize fix in Finder.
A TOC regression test verifies that part and subsection entries sharing a spine
file stay selected after a jump and track scrolling within that file. A probe with
the reported EPUB verified both the `II` and `COMIC BOOKS VERSUS THE NAZIS` jumps.
The user confirmed both jumps, text copy, and pinch zoom in Finder.

Two end-to-end harness passes per book stayed below the 100 MiB native budget:

| Book | Spine sections visited | Max frames mounted | Native peak | WebContent sampled lifetime peak |
| --- | ---: | ---: | ---: | ---: |
| Generated long EPUB | 320 | 2 | 27.7 MiB | 112.4 MiB |
| The Yellow Peril | 19 | 5 | 69.7 MiB | 151.5 MiB |

The reader normally mounts at most 16 frames and expands the allowance only to
cover a tall viewport. It limits thumbnail captures to one in flight and decoded
sidebar images to 20. A temporary cache stores up to 256 PNGs or 8 MiB
per preview. Tests verify reuse for an evicted chapter without navigation,
layout invalidation, disk eviction, and session cleanup. WebKit networking and
GPU processes are separate from the native measurement. Raw local diagnostics
are in `build/phase1-traversal/`.

A generated 4,621,721-byte XHTML entry renders as 48 windows for both the ZIP and
directory package. The first/middle/far/last PNGs show the expected content through
passage 28,000. Two full traversal passes visited all 48 windows, mounted at most 2
at once, and held the host peak at 29.3 MiB. Sampled WebContent working footprint
was 34–77 MiB, with a 102.4 MiB lifetime peak. Tests cover cross-window links and
TOC jumps, local assets, TOC-free scrollbar jumps, and late images above the reading
position. Diagnostic logs are in `build/phase1-traversal-final/`.

Oversized XHTML now stages only when reached. For matching ZIP and directory
fixtures with long chapters at positions 2, 4, and 8, signed harness snapshots
at page 1 staged none, the middle staged only chapter 4, and direct far and end
jumps staged only chapter 8. The highest native peak across the final snapshot
matrix was 53.6 MiB. Tests cover a tall viewport of short chapters, a logical
scroll range beyond WebKit’s layout limit, an oversized seam with forced scratch
eviction, and decoding only viewport images for a snapshot. The signed app was
installed and both extensions registered. `qlmanage -p` did not verify dispatch,
but the user confirmed in Finder that the unpacked EPUB package opened, the TOC
jump worked, and a distant thumbnail placeholder became an image after selection.

**Phase 1 complete:** Finder visual acceptance passed. The harness verified focus-scoped
Up/Down at the first and last page and across a chapter boundary. Independent
oversized windows can reset some author layout state (for example list numbering
across a seam).

**Deferred follow-up (not a Phase 1 gate):**
- [ ] Investigate whether Finder Quick Look can forward plain Up/Down to the focused
      EPUB Page Thumbnails list without intercepting normal Finder keys elsewhere. On
      the tested build Finder used those keys to switch files. Use thumbnail clicks in
      Finder or the interactive harness for keyboard page stepping.

## Phase 2: EPUB preview only
The Finder cover-thumbnail work is skipped by decision. Keep the Space-bar EPUB
preview and its in-preview Page Thumbnails sidebar; leave EPUB file icons and
gallery thumbnails to macOS or other providers.

- [x] Stop bundling and registering the Phase 0 EPUB file-thumbnail extension.
- [x] Verify the preview-only build and check for stale registration after replacing
      the previously installed app. The `--thumbnail` harness remains a local scaffold.

**Done when:** the installed BookLook registers only its preview extension, and EPUBs
still open via Space in Finder with the Page Thumbnails sidebar working.

**Verification (macOS 26.5.2):** The signed app in `~/Applications` contains only
`BookLookPreview.appex`. PlugInKit lists `local.booklook.preview` at that path and
no `local.booklook.thumbnail` matches after unregistering four old development
copies. All 30 tests passed. The first, middle, far, and final screenshots for both
EPUB samples and the local 16/128/512 px placeholder PNGs were inspected. Two
end-to-end passes through *The Yellow Peril* visited all 19 sections, with at most
five frames mounted and 78.4 MiB peak native memory. See `build/phase2-preview-only/`
for logs and images.

`qlmanage -p` did not produce a preview. **Phase 2 closed by user decision:**
the Finder visual check was closed without recording a pass. The remaining question
was what a “page” means for reflowable EPUBs, not an implementation issue.

## Phase 3: DjVu
**File type**
- On the development Mac, UniformTypeIdentifiers resolves both `.djvu` and `.djv` to
  DjView’s `org.djvuzone.djvulibre.djvu` (`mdls` did not return a type for the sample).
  Reuse that identifier and import it in the host as a fallback for Macs without DjView
  (MIME `image/vnd.djvu`; conforms to `public.data` and `public.image`).

**Rendering**
- DjVuLibre's `ddjvuapi`, built from source as a static library linked into a
  sandboxed decoder worker (not Homebrew dylibs). The preview hands the selected
  file descriptor to a bundled XPC supervisor that runs and reaps the worker.
  DjVuLibre is GPL-2.0-or-later. This is for personal use; ask before doing
  anything that assumes distribution.
- Use a 512 MiB worker memory budget with one active worker per host, separate
  from the 100 MiB preview-process development target. On a budget stop, show
  **Page too big** in that page's numbered slot without moving the reader or
  retrying automatically. Use a fresh worker when the reader moves to another
  page. Unknown worker failures get a generic page error.
- Native virtualized page view: lay out all pages, render visible pages ± a
  buffer at the current zoom, bound retained tiles and thumbnails, and re-render
  sharper after zooming.
- Thumbnail sidebar rendered lazily the same way, at low resolution.
- Hidden text layer, if present, overlaid for selection and copy.
- Indirect (multi-file) documents reference sibling files the sandbox won't allow
  reading: show what's available and a clear message for the rest.

**Preview only:** BookLook opens DjVu with Space in Finder. The sidebar thumbnails
are part of the preview; do not bundle or register a Finder file-thumbnail provider.

**Done when:** every bundled DjVu sample is browsable end to end, including a 500+
page book. Thumbnails within the preview jump to the numbered document pages, zoom
re-renders sharply, memory stays bounded, and selection and copy work where a text
layer exists. Indirect documents explain any pages unavailable to the sandbox.
An over-budget page shows **Page too big** and another page renders in the same
preview. Finder opens `.djvu` and `.djv` through the preview extension.

**Apply checkpoint:** OpenSpec tasks 1.1–4.1 are complete; Finder worked on
macOS 26.5.2. The deployment floor is now macOS 15 (Sequoia), not 14.
This is a build-setting change to keep the release before Tahoe in scope
without rewriting the reader or decoder. The arm64 build links DjVuLibre and
libjpeg-turbo only into the sandbox-inheriting worker. Both the host and
preview extension bundle a signed XPC supervisor and worker. The signed
host sent a read-only descriptor for the 544-page sample and got the correct
count twice through the same connection, using two separately reaped workers
(`build/djvu-task-1.3.log`).
The new signed app passed all 35 tests on macOS 26.5.2; the app, framework,
preview extension, and both copies of the supervisor and worker declare
a macOS 15.0 minimum. The installed preview still reaches its nested worker
(`build/macos15-worker.log` and `build/macos15-extension.log`).

The signed worker lifecycle check rendered the large JPEG layer, rejected
invalid tile dimensions and truncated input, and exercised cancellation and
connection replacement. Logs showed 11 workers, four killed and reaped on
cancellation, with no overlapping worker lifetimes (`build/djvu-task-1.4-processes.log`).

Under the signed host sandbox, `proc_pidinfo` returned resident size for the
worker; `proc_pid_rusage` did not provide a usable physical-footprint reading.
The 4,200 × 4,200 JPEG page rendered at about 110 MiB sampled resident peak
under the 512 MiB threshold. A low Debug-only threshold triggered a confirmed
kill and reap, then a fresh worker rendered page 2 on the same connection.
A worker that killed itself was reported separately as a generic failure
(`build/djvu-task-1.5-processes.log`). The threshold is sampled, not an
allocator cap.

Task 1.2 is complete. The descriptor check reached page 1,801 in a 927 MiB
test bundle with 11,044 bytes of `pread` input and 3.52 MiB peak standalone
footprint. Both pages of a readable indirect index were unavailable without
opening either sibling. Standalone and bundled DjVu pages, internal shared
dictionaries, and a small JPEG layer rendered. See `build/djvu-task-1.2.log`.

Task 2.1 passed in the signed offscreen reader. With the 544-page sample’s
last scan rotated, the reader jumped from page 1 to 543 with fewer than ten
measured pages, preserved the page-544 anchor on resize, and returned to page 1
(`build/djvu-task-2.1.log`).

Task 2.2 passed in the signed reader. A numbered budget error persisted on
revisit, the following page rendered in the same reader, and an unexplained
worker stop produced the generic page message. The rotated stripes matched
the expected top-to-bottom colors, zoom replaced provisional images with
higher-resolution tiles, and the tile cache stayed below 16 MiB. See
`build/djvu-task-2.2.log` and `build/djvu-reader-tiles/`.

Task 2.3 passed in the signed reader. Sidebar-only scrolling left the reader
at page 1, a not-yet-rendered row jumped to page 520, and the selection
followed the reader. Collapse and reopen kept the same anchor. Only visible
rows were requested, behind the viewport tiles. See `build/djvu-task-2.3.log`.

Task 2.4 passed in the signed reader using three known word boxes. Text boxes
aligned in both file orientations and at fit and zoom; Copy kept Unicode and
source reading order, and the image-only page remained readable without a
selection. See `build/djvu-task-2.4.log`.

Tasks 3.1 and 3.2 passed: the host and preview use shared format routing;
switching readers and resizing passed XCTest. The signed harness returned
544 pages for both suffixes, wrote first, middle, far and last PNGs, and
returned nonzero without a PNG for an unavailable page, invalid page,
timeout, unwritable output and budget stop. The EPUB counts (49 and 241 at
the snapshot layout), snapshots, and local placeholder command still passed.
See `build/djvu-task-3.2-final.log`, `build/djvu-harness/`, and
`build/djvu-epub-regression-final/`.

Task 4.1 passed: 35 XCTest tests, signed PNG inspection for all three local
books, and 544 pages reached and rendered in each direction in one UI process.
An INFO-only page is white, not a render failure. Detaching raster data from
IPC buffers and disabling redundant AppKit image caching kept the final UI
lifetime peak at 98,829,176 B (94.3 MiB) against 100 MiB; retained packed
tiles peaked at 1.5 MiB. The 927 MiB, 1,801-page fixture supported a cold
sidebar jump to 1,800, zoom, and rapid document replacement. The traversal
supervisor reaped all 2,726 workers it started, including 1,077 stopped on
cancellation. Its physical footprint was 7,225,752 B; normal workers peaked
at 14,532,608 B sampled resident size against 512 MiB. See
`build/djvu-task-4.1-traversal.log` and `build/djvu-task-4.1-processes.log`.

Task 4.2 is closed: the signed app is installed in `~/Applications`. PlugInKit
selected its preview and found no BookLook file-thumbnail provider. Actual
`qlmanage` runs for `.djvu` and `.djv` reached the installed preview extension’s
nested XPC supervisor. A 16,000 × 16,000 JPEG test scan crossed the default
budget at 537,116,672 B resident size; the supervisor killed and reaped that
worker and reaped further successful workers in the same extension session
(`build/finder-djvu/extension-budget.log`). Separately, the user confirmed
the Finder check worked and reported that page rendering felt slow. Both
suffixes resolve to the expected UTI on this Mac, where DjView exports it.
Testing on a Mac without DjView or another DjVu type exporter was cancelled
by the user; the imported fallback remains implemented but unverified.
macOS 15 runtime is also unverified. Manual Finder test files are
`build/finder-djvu/Sample-book.djv` and `build/finder-djvu/Page-budget.djvu`.

**Page-batching follow-up — verification in progress:** Interactive raster now
uses one disposable worker and one decode for the missing visible tiles of a
page. The bounded protocol accepts several page jobs; production sends one.
A signed three-page fixture verified ordered outcomes, rotated pixels, and
recovery after a worker stops on the middle page.

In three signed offscreen runs per build at 800 × 560 points, 2× backing:

| Scenario | First pixels, per-tile → batched | Full viewport, per-tile → batched | Raster starts / page decodes |
| --- | --- | --- | --- |
| Cold page 1 | 136–150 → 264–284 ms | 1,055–1,226 → 271–290 ms | 9 → 1 |
| Far jump to 543 | 68–87 → 42–57 ms | 440–644 → 47–67 ms | 9 → 1 |
| Settled zoom on 543 | 169–190 → 141–164 ms | 708–807 → 152–173 ms | 12 → 1 |

Peak UI physical footprint was 85.9 → 83.3 MiB; supervisor physical
footprint 8.5 → 18.8 MiB; sampled worker resident size 15.2 → 15.5 MiB.
The cold first pixels arrive later because each page group is published
together. These are harness draw times, not Finder presentation timings.
Raw samples: `build/batch-baseline/capture/results.tsv` and
`build/djvu-viewport/performance/results.tsv`.

**Initial traversal regression:** Both passes of 544 pages and the cold jump
to page 1,800 of a 927 MiB fixture completed. However, three batched traversal
runs peaked at 442–489 MiB UI footprint, against the 100 MiB target and
the prior verified traversal at 94.3 MiB. App-managed raster storage peaked
at 11.3 MiB. One traced run reaped all 2,681 workers, with 1,088 raster page
starts; supervisor peak was 14.7 MiB and sampled worker RSS 15.3 MiB, well
below 512 MiB. Explicit autorelease pooling and direct Core Graphics
drawing did not resolve the traversal spike.

A memory graph on macOS 26.5.2 traced a tile-sized `CFData` allocation
from `DjVuPreviewController.finishRaster` through `CGDataProvider`,
`CGImage`, and `CGDisplayList` to the `DjVuCanvas` AppKit backing layer.
One backing store accounted for about 161 MiB of reachable allocations;
the graph counted about 202 MiB of `CFData` byte storage overall, versus
at most 11.3 MiB of active tiles recorded by the reader. Two controls
skipped only the canvas tile draw call, leaving decoding, cache commits,
and traversal intact. Both completed under budget, at 85.0 and 94.9 MiB
UI footprint. One overlapping-build control stopped on a render error
and was replaced by an isolated signed bundle run. The diagnostic switch
was removed. This identifies retained drawing commands in the offscreen
harness, not a proven Finder leak.

Logs: `build/djvu-batch-final/traversal.log` and
`build/djvu-batch-final/memory-trace/` (see `stacks/pixel-roots.txt`,
`stacks/pixel-allocation.txt`, `stacks/reference-tree.txt`,
`no-tile-draw/app.log`, and `no-tile-draw-isolated/app.log`).

**Viewport fix:** The full-height canvas now handles scroll geometry and
input only. A child view aligned with the visible clip paints all current
pixels in viewport-local coordinates. With drawing enabled, both complete
traversal runs peaked at 85.8–86.5 MiB. The final run reaped all 2,695 workers
(1,088 raster page starts) and peaked at 14.7 MiB supervisor physical
footprint, 14.8 MiB sampled worker RSS, and 11.3 MiB retained tiles. Bounds,
far jump, resize, horizontal pan, rotated pixels, sidebar and Copy were
verified. See `build/djvu-viewport/traversal-final.log` and
`build/djvu-viewport/traversal-processes.log`.

**Retina resize and zoom measurements:** The 1,440 × 900 point 2× resize/rapid-zoom
check still exceeded 100 MiB. The original per-tile build reached
153–165 MiB, the batched full-height canvas reached 86–120 MiB, and the
new viewport with the horizontal pan check reached 119–128 MiB while
retaining only 5.6 MiB of tiles. Disabling AppKit scroll copying did not
resolve it and was reverted. See `build/batch-high-baseline/`,
`build/djvu-batch-final/high-density-*.log`, and
`build/djvu-viewport/final-high-density-*.log`. The production app is
unchanged; the Finder check below used a separate signed probe.

The isolated Retina trace reproduces the spike with resize alone
(118.5–132.3 MiB). Rapid zoom at the original 800 × 560 point size stays
at 79.3–88.2 MiB; full resize and zoom with tile drawing skipped stays
at 75.0–78.9 MiB with the same 5.6 MiB of settled tiles. The resize and
zoom calls themselves did not raise the high-water mark. One capture
crossed 108 MiB on the first redraw, roughly 5 ms after issuing zoom
and before the settled raster reply.

At 109.0 MiB process footprint, `vmmap` showed 80.6 MiB in four Core
Animation drawables: three old 1600 × 1120 surfaces at 13.7 MiB resident
each, and one new 2880 × 1824 surface at 39.6 MiB resident. These were
`RGhA` (64-bit half-float RGBA); the same overlap appeared in the
resize-only run. The heap graph reported only 6.8 MiB of CFData byte
storage. A different run captured after settling showed the old
surfaces nonresident and only 39.6 MiB of drawable memory. These are
offscreen AppKit results on macOS 26.5.2, not proof that Finder uses the
same compositor configuration. A disk tile cache would not address
the overlapping drawables.

Trace: `build/djvu-retina-trace/runs/` (`repeat-*` for checkpoints,
`threshold-108/` and `resize-peak/` for live surface captures,
`settled-after-pan/` for the settled comparison). Instrumentation lives
only in the ignored diagnostic build; the installed app is unchanged.

**Finder probe:** The same reader ran in a separately registered extension
for `.booklook-djvu-probe` only. In the manual Finder session, preview
process 58901 rendered page 1, resized between 289 × 380 and 1,535 × 974
points at 2×, then zoomed at a fixed 1,013 × 997 points. After the user
closed the panel, that same process reported a lifetime peak physical
footprint of 473,154,472 B (451.2 MiB) and a current footprint of
60,588,944 B (57.8 MiB). The peak was in the preview, not the decoder;
the panel did not terminate during the test. The live recorder expired
before the run, so this does not isolate startup, resize, or zoom or
establish that drawables account for the Finder peak. Capture a live
trace in Finder before attributing it to the offscreen AppKit mechanism.
See `build/finder-retina-probe/finder-persisted.log` and
`build/finder-retina-probe/post-finder/footprint.tsv`.

The repeat captured 9,968 live samples in the same preview process. It
rose from 57.5 MiB before opening to 446.0 MiB sampled during a resize
on page 1 (1,544 × 996 points at 2×, no zoom yet). Resize also reached
409.5 MiB around bilevel page 9 and 428.9 MiB around page 14, which has
color layers. Zoom at fixed size also spiked (up to 323.0 MiB). Sampled
worker RSS peaked at 14.5 MiB and supervisor lifetime physical footprint
at 29.7 MiB. The preview remained alive and returned to 51.0–60.1 MiB
after close. The earlier 451.2 MiB lifetime peak did not change.

A live `vmmap` capture during resizing showed a 299.4 MiB preview
footprint, including 130.8 MiB of dirty `RGhA` IOSurfaces (three Core
Animation drawables: two 2,912 × 1,984 and one 2,816 × 1,984) and
119.6 MiB of dirty `owned unmapped (graphics)`. The malloc zones held
21.2 MiB of live allocations. This confirms a graphics-backed spike
in Finder itself; the capture is separate from the 446.0 MiB sample.
Logs: `build/finder-retina-probe/finder.YvX66sU8/` (`footprint.tsv`,
`events.log`, and `vmmap-58901-1796407700585.txt`).

**Decision:** Defer further resize/zoom memory optimization. The external
research did not establish a published fixed limit for macOS Quick Look
preview extensions. The Finder probe survived the measured spikes on this
Mac and released memory after closing; this does not establish behavior on
other macOS builds or under pressure. Keep 100 MiB as a development target
for routine preview use, not a hard cutoff for live resizing. The separate
512 MiB decoder-worker budget is unchanged. Revisit if Finder starts
terminating previews or memory remains elevated after the view settles.

**Installed batch build:** All 40 XCTest cases passed and a clean signed
build was installed in `~/Applications`. PlugInKit selected the installed
preview and found no BookLook file-thumbnail provider. `qlmanage` reached
the installed extension’s nested XPC supervisor: the `.djv` sample
rendered, and the `.djvu` budget fixture crossed the 512 MiB worker
threshold at 538,050,560 B sampled RSS. The supervisor killed and reaped
that worker and a new worker rendered page 2 in the same session. The
threshold was reached about 4.9 seconds after the worker started page 1
in this command-line run. See
`build/batch-closeout/{test-retry,extension-sample-final,extension}.log`.

Separately, the user confirmed both Finder fixtures worked. The budget
fixture recovered, but there was a noticeable wait before **Page too big**
appeared; no Finder timing was measured.

A valid 4,200 × 4,200 JPEG layer, however, reached 104.5 MiB peak process footprint
for a 240 × 320 output. The decoder builds a full RGB stream and then a full pixmap,
so output tiling alone cannot enforce the 100 MiB development budget. See the
[decoder probe](Vendor/DjVuCodec/README.md#reproduce-the-decoder-memory-check).

**Decoder isolation trial:** A temporary test-only probe used a separate file
suffix and left the installed BookLook unchanged. The probe and its registration
were removed after the trial. On macOS 26.5.2, `qlmanage` loaded its ad-hoc-signed
preview extension, which passed the selected
file descriptor to its nested XPC supervisor. The supervisor killed and reaped the
decoder worker after a full frame; a fresh worker rendered page 2 and the same preview
session set the new image. The sandboxed host smoke test and the manual Finder
Space-bar test also passed. A follow-up `qlmanage` trial held touched allocations
of 256 MiB and 1 GiB in workers for two seconds (259 MiB and 1,027 MiB measured
footprint); both survived until the deliberate kill, and their preview sessions
recovered. In separate manual Finder observation runs, the 1 GiB and 2 GiB
workers held about 1,027 MiB and 2,052 MiB of physical footprint for eight
seconds, exited normally without a supervisor signal, and the same preview
and supervisor processes rendered page 2 with fresh workers. No OOM kill
was observed. This does not establish behavior under OS memory pressure,
production memory bounds, or runtime compatibility on older macOS releases. The production
design above is approved for Phase 3.
