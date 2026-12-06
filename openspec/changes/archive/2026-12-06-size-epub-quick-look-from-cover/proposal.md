# Proposal

## Why

BookLook’s fixed initial sizing limits can leave portrait EPUB and DjVu previews noticeably smaller than stock PDF Quick Look on tall displays. Use the display and the document’s proportions to request a larger initial reading area without changing how the book renders.

## What Changes

- Target an initial outer window height of 90% of the display height for both EPUB and DjVu, bounded by usable display space. A wide document can reach the width bound first and open shorter.
- Use one size calculation for both readers. EPUB supplies the declared local cover’s displayed proportions; DjVu supplies the first page’s displayed proportions. Each reader supplies its own sidebar, controls, and margin allowances.
- Keep the bounded metadata lookups. If EPUB cannot determine a usable cover ratio, size its default portrait pane for the display. DjVu still requests no size if it cannot determine usable first-page proportions. Use the current fixed sizing policy if no usable screen geometry is available.
- Keep the request advisory. Finder owns the panel; BookLook will not override a manual resize when switching files or resize in response to late metadata, navigation, zoom, or display changes.
- Do not add, reorder, replace, or specially fit book pages. Cover metadata affects only the initial size preference, even when the book opens on different content.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `quick-look-integration`: Use screen-aware initial bounds for EPUB and DjVu while preserving the format-specific aspect-ratio sources and Finder-owned layout.

## Impact

Affects the Quick Look adapter, shared size calculation, EPUB and DjVu sizing inputs, and their tests. No new dependency, entitlement, or registration. Reading layout rules, pagination, thumbnails, and standalone harness defaults are unchanged.
