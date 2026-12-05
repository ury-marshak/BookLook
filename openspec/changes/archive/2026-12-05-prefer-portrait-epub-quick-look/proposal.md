# Proposal

## Why

A wide, shallow Finder Quick Look panel can cut tall EPUB artwork across screenfuls or leave little room for a whole DjVu page. BookLook can request a better starting shape without taking control of Finder’s window.

## What Changes

- Keep the portrait reading-pane preference for reflowable EPUBs, with room for the existing sidebar.
- For DjVu, prefer a reading area shaped like the first page in its displayed orientation, with room for the sidebar and controls. Use metadata, not a raster render, to determine the proportions; open without a hint if the metadata cannot be obtained promptly.
- Keep both preferences advisory. Respect the viewport Finder actually supplies and do not resize the window in response to late metadata, navigation, or user resizing.
- Verify in Finder whether the host uses each hint, including a landscape DjVu first page and an illustrated EPUB. Do not promise an exact panel size or that every cover fits.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `quick-look-integration`: Specify format-specific initial size preferences for EPUB and DjVu and their host-controlled fallback.

## Impact

The Quick Look adapter, DjVu startup metadata handoff, and their tests change. DjVu raster rendering and continuous scrolling, the standalone app and snapshot harness defaults, EPUB pagination and artwork fitting, thumbnail scheduling, and Finder file-thumbnail registration remain unchanged.
