# Proposal

## Why

A newly opened EPUB typically shows only the current reading page’s thumbnail because BookLook can create new images only from the reading pane. The thumbnail sidebar should fill in the rows the user is looking at, even when they browse the sidebar without navigating the book.

## What Changes

- Generate missing thumbnails in the background for rows visible in the EPUB Page Thumbnails sidebar, including rows that refer to unloaded chapters. Do not render offscreen rows merely because they are selected, or pre-render the whole book.
- Replace pending demand when the sidebar scrolls: keep overlapping rows, drop rows that leave view, and add newly visible rows. Cancel obsolete in-flight work where possible; otherwise discard its stale result.
- Keep foreground reading and navigation independent and higher priority. Browsing thumbnails must not move or reload the live reading pane or update its measurements.
- Reuse compatible completed thumbnails in the existing bounded preview cache, and reject images for a different page target, layout, or book. Keep numbered placeholders until images are ready or if a thumbnail cannot be rendered.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `epub-reading`: Replace the prohibition on loading distant content for thumbnails with a bounded, isolated exception for visible sidebar rows. Keep estimated-page navigation and preview-scoped cache behavior.

## Impact

Changes the EPUB sidebar, preview controller, WebKit page capture and resource-loading path, plus reader tests and README guidance. No changes to DjVu, Finder file-thumbnail registration, the standalone `--thumbnail` command, or EPUB pagination semantics.
