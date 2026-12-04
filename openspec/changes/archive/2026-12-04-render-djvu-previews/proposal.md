# Proposal

## Why

BookLook opens EPUBs in Finder Quick Look, but cannot preview DjVu scans. Phase 3 adds a reader for `.djvu` and `.djv`; unlike reflowable EPUB screens, DjVu page numbers are fixed by the document.

## What Changes

- Open DjVu with Space in Finder using the existing preview extension. Do not add a Finder file-thumbnail extension or change EPUB behavior.
- Browse single-page and bundled multi-page DjVu files in a continuous, zoomable view with a collapsible page thumbnail sidebar. Jump to any page without decoding the intervening pages.
- Select and copy embedded text when present. Show clear unavailable-page states when an indirect document needs inaccessible components, and clean errors for unreadable files.
- Keep the preview open when an individual scan exceeds the decoder's memory budget. Show “Page too big” in that numbered page's slot and let the reader continue to other pages.
- Add DjVu to the existing interactive and offscreen harness commands, using one-based document pages rather than EPUB's estimated screens.
- Set the arm64 deployment minimum to macOS 15 (Sequoia) for EPUB and DjVu builds. This changes build settings, not preview behavior.

## Capabilities

### New Capabilities

- `djvu-reading`: Windowed DjVu preview, fixed-page navigation, zoom, embedded text selection, and recovery from page-local decoding failures.

### Modified Capabilities

- `quick-look-integration`: Register the existing preview extension for DjVu without supplying Finder thumbnails.
- `preview-harness`: Accept DjVu in the reader commands and resolve DjVu snapshot targets by document page number.

## Impact

- `BookLookKit` gains the native reader and shares format selection and lifecycle across the host and Quick Look. A bundled sandboxed XPC supervisor runs the source-built DjVuLibre decoder in a replaceable worker, outside the preview process. This needs no additional extension registration or broader file permissions.
- The local verification sample is a bundled 544-page DjVu with an embedded text layer. Generated fixtures will cover standalone pages, mixed sizes, rotation, no-text pages, inaccessible indirect components, and recovery from a worker memory-budget stop.
- This is for personal use. Public distribution and GPL compliance for distributing a linked build are out of scope.
