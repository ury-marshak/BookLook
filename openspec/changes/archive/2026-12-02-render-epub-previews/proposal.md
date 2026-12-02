# Proposal

## Why

BookLook's Finder preview currently proves that the extension loads, but it doesn't show the book. Phase 1 makes EPUBs readable from Quick Look without opening another app or loading the whole book into memory.

## What Changes

- Replace the EPUB preview placeholder with a view-based reader for ZIP and directory-package EPUBs, including EPUB 2 and EPUB 3 navigation and local resources.
- Provide continuous, windowed scrolling and a whole-book scrollbar in a full-height reading pane. The always-visible left sidebar has Contents and Page Thumbnails icons at the top and an estimated page indicator at the bottom. The TOC supports chapter and anchor jumps; the thumbnail list offers one entry per estimated page. Pages without a rendered thumbnail show “Page N”; selecting any entry jumps to that page.
- Support text selection and copy, light and dark appearance, pinch and keyboard zoom, and Page Up/Down and Home/End. The focused thumbnail list steps between pages when the host delivers plain Up/Down. Space, Escape, and other Finder arrow handling are unchanged.
- Render book content offline without running publisher scripts. Show a clean error for malformed or unreadable books.
- Use the same reader for harness `--open` and page-based PNG snapshots, retaining peak-memory checks. The setup window and placeholder thumbnails do not change.
- Out of scope: changing Finder’s delivery of plain Up/Down to the focused list, rendering covers in Finder thumbnails, DjVu, DRM handling, and distribution. The reader indexes cover metadata for later use but does not generate cover artwork.

## Capabilities

### New Capabilities

- `epub-reading`: Opening, rendering, and navigating the complete EPUB with bounded working memory and offline resource isolation.

### Modified Capabilities

- `quick-look-integration`: Replace the Finder preview placeholder with the shared EPUB reader; preserve the extension IDs, setup help, Finder thumbnail behavior, and normal Finder key handling outside the focused thumbnail list.
- `preview-harness`: Exercise the reader interactively and capture an estimated EPUB page instead of the single placeholder page.

## Impact

Changes BookLookKit, the view-based preview adapter, the host preview harness, and `project.yml` (ZIPFoundation via SPM and preview tests). The dependency is [`bootstrap-quick-look-extensions`](../bootstrap-quick-look-extensions/proposal.md): it is implemented but not archived, so the two modified deltas target its exact capability paths and requirement names. Land those baseline specs before syncing or archiving this change. This is Phase 1 of [`roadmap.md`](../../../roadmap.md).
