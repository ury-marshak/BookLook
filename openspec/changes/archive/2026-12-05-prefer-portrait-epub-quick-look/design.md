# Design

## Context

`Sources/BookLookPreview/PreviewViewController.swift` now sends a 685 × 720 point EPUB hint and clears it for DjVu. In the isolated Finder A/B test, Finder used the EPUB hint on open and allowed manual resize. In a local AppKit test host, the hint acts like a low-priority size constraint; the resize fixture therefore supplies explicit host-owned bounds. See `verification.md` for the distinction. DjVu startup currently opens the authorized file, requests the page count and then measures nearby pages through its sandboxed worker.

## Goals / Non-Goals

**Goals:** Keep the EPUB portrait hint; derive a single advisory DjVu hint from the first page’s displayed dimensions without delaying normal startup beyond a short deadline.

**Non-Goals:** No direct window sizing, aspect lock, display-specific placement, per-page resizing, EPUB artwork detection, or standalone window sizing change.

## Decisions

1. **Set the hint only at preparation time.** Use the top-level adapter’s public `preferredContentSize`. Keep children pinned to the actual bounds. Compute a hint for the current file or restore the default/no-hint value; never reuse another file’s size. Do not write to `NSWindow`, install size constraints in production, or update the preference from layout, zoom, scroll, or navigation callbacks.
2. **Keep EPUB’s existing 685 × 720 point hint.** That is a 480 × 720 point (2:3) reading pane plus the shared 205-point sidebar width. Return it without waiting for EPUB content.
3. **Fit the displayed first DjVu page, then add the reader’s chrome.** Fit page 1’s aspect ratio proportionally inside a nominal 720 × 720 point page area. Add the existing sidebar width, footer height, and page margins using the reader’s geometry, not a second set of constants. Keep at least 240 points of page-area height; a very wide page will have extra space. If fitting a very tall page would require a page-area width below 240 points, omit the hint: enlarging it would cause the width-fit reader to crop the page. The worker’s dimensions already account for quarter-turn rotation. Finder still handles screen fit and chrome outside the reader.
4. **Share the first-page metadata with normal startup.** Use the existing authorized file descriptor and sandboxed metadata path; do not render pixels, read another file, or perform synchronous decoding in the preview just to compute the hint. Reuse the result for page layout instead of doing a second page-info lookup. Allow a short, independently enforced preparation deadline for the hint (initial target: at most 250 ms); measure cold runs, including worker startup. On invalid, unavailable, or late metadata, finish preparation without a hint and let the reader continue its regular work. A late result may refine the layout, never the hint. Guard close and file replacement so a completed request cannot size a different preview.
5. **Test the requested dimensions separately from Finder’s choice.** Verify geometry, deadlines, metadata reuse and host-driven resizing in tests; compare fresh opens, page changes and manual resizes with the signed Finder preview for both formats. A harness or `qlmanage` pass does not prove what Finder does.

## Risks / Trade-offs

- **Metadata can be slow or unavailable.** → Measure the bounded wait independently of first-pixel time. Preserve normal preview/error behavior and do not wait for the worker’s general timeout to choose a panel size.
- **Finder can clamp or ignore the preference.** → Record the requested aspect ratio and actual content bounds separately; do not try to force a match.
- **A taller EPUB panel does not guarantee every cover fits.** → Check the original example if available, but keep full-image fitting out of scope.

## Migration Plan

No persistent state or registration changes. Use the standard signed build and whole-bundle installation; rollback by restoring the previous app bundle.
