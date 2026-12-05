# Spec Delta

## ADDED Requirements

### Requirement: Prefer a portrait reading pane for initial EPUB Quick Look
When preparing an EPUB preview, BookLook SHALL express an initial size preference that accommodates the existing sidebar and leaves a portrait-shaped reading pane. Finder SHALL remain responsible for the actual panel size. BookLook SHALL adapt to the viewport Finder supplies and SHALL NOT force or repeatedly reapply the preferred size.

#### Scenario: Open an EPUB with its sidebar
- **WHEN** Finder asks BookLook to prepare an EPUB Quick Look preview
- **THEN** BookLook supplies an initial preferred content size with room for the sidebar and a reading pane taller than it is wide, without delaying the preview for book layout or thumbnail generation

#### Scenario: Finder chooses another size or the user resizes
- **WHEN** Finder supplies a different initial viewport, resizes the panel, or restores a remembered size
- **THEN** the EPUB reader lays out in the available bounds without BookLook changing the window frame or reissuing a size request in response to layout, zoom, scrolling, or thumbnail updates

### Requirement: Prefer the first page’s displayed proportions for initial DjVu Quick Look
BookLook SHALL derive an advisory initial DjVu size from the first page’s displayed proportions, allowing room for the sidebar, controls, and margins. The size lookup SHALL use metadata without rasterizing the page and SHALL have a brief, bounded wait. Finder SHALL control the actual panel size.

#### Scenario: Open a DjVu with promptly available first-page dimensions
- **WHEN** a DjVu’s first-page dimensions are available during preparation
- **THEN** BookLook requests a size that leaves room for the first page at its displayed aspect ratio and for the reader controls, within usable size bounds
- **AND** a rotated first page is sized in its displayed orientation, not its stored orientation

#### Scenario: First-page dimensions are unavailable or late
- **WHEN** usable first-page metadata cannot be obtained before the initial size deadline
- **THEN** BookLook finishes preparation without a size preference and continues the normal preview or error path
- **AND** later metadata does not resize the panel

#### Scenario: Resize or move to a page of a different shape
- **WHEN** Finder supplies different bounds, the reader resizes the panel, or the reader navigates to a page with other proportions
- **THEN** BookLook lays out in the supplied bounds without changing the panel frame or reissuing the size preference

#### Scenario: Reuse the adapter for another file
- **WHEN** Quick Look replaces an EPUB or DjVu preview with another file before or after a DjVu metadata lookup finishes
- **THEN** the new preview uses only its own size preference or no preference, and obsolete metadata cannot change it
