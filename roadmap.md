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
- Collapsible sidebar with the TOC. Clicking an entry jumps there, loading that window if needed.
- Zoom via pinch and ⌘+/−/0 (scales text and reflows). Page Up/Down, Home/End.
- Book CSS kept but normalized: margins, max line width, dark mode.

**Safety**
- Strip the book's own scripts and block external loads, e.g. with a CSP header from
  the scheme handler. Only our injected script runs.
- If `WKWebView` renders blank inside the sandboxed extension, a known fix is adding the
  `com.apple.security.network.client` entitlement. It's still not allowed to fetch anything.
- If another installed extension also claims EPUB, find it with
  `pluginkit -m -v -p com.apple.quicklook.preview` and tell me.

**Done when:** every EPUB sample renders correctly at the start, middle and end. TOC jumps
work in both directions. The scroll position stays stable while chapters load and evict.
Memory stays bounded scrolling the largest sample end to end. The broken sample shows a
clean error. Directory-package EPUBs work.

## Phase 2: EPUB thumbnail
- [ ] Draw the cover image, scaled to the requested size, with fast paths: read only the
      OPF and the cover entry from the zip; never parse chapters.
- [ ] No cover: generate a simple cover with the title and author.
- [ ] Respect the thumbnail memory budget. Downsample large covers with ImageIO
      (`CGImageSourceCreateThumbnailAtIndex`) rather than decoding at full size.

**Done when:** harness thumbnails look right for every sample at 16, 128 and 512 px, with
low peak memory. Covers appear in Finder icon and gallery views.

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
