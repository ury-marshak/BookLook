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
- First check what UTI the system assigns: `mdls -name kMDItemContentType samples/*.djvu`.
  If an installed app already declares a DjVu UTI, reuse that identifier. Otherwise declare
  one with `UTImportedTypeDeclarations` in the host app (extensions `djvu`, `djv`;
  MIME `image/vnd.djvu`; conforms to `public.data`, `public.image`).

**Rendering**
- DjVuLibre's `ddjvuapi`, built from source as a static library linked into
  `BookLookKit` (not Homebrew dylibs). DjVuLibre is GPL-2. That's fine for personal use;
  tell me before doing anything that assumes distribution.
- Native virtualized page view (`NSCollectionView` or a custom tiled scroll view): lay
  out all pages from their sizes, render visible pages ± a buffer at the current zoom on a
  background queue, cache with an LRU bound, re-render sharper after zooming. Decode only
  what's visible: DjVu decoding happens in our process and counts against the memory limit.
- Thumbnail sidebar rendered lazily the same way, at low resolution.
- Hidden text layer, if present, overlaid for selection and copy.
- Indirect (multi-file) documents reference sibling files the sandbox won't allow
  reading: show what's available and a clear message for the rest.

**Thumbnail:** render the first page at the requested size, within the thumbnail memory budget.

**Done when:** every DjVu sample is browsable end to end, including a 500+ page one.
Thumbnail-sidebar jumps work. Zoom re-renders sharply. Memory stays bounded. Text
selection works on samples with a text layer. Finder shows first-page thumbnails.
