# Spec Delta

## MODIFIED Requirements

### Requirement: Navigate using page thumbnails
The sidebar SHALL open in Page Thumbnails mode with one entry per estimated page, using the same estimate as the page indicator. Entries SHALL display a rendered thumbnail when available and “Page N” otherwise. Selecting either SHALL jump to that page. Background generation SHALL be driven only by visible sidebar rows and SHALL keep work and retention bounded. It SHALL NOT move the reading pane or compete with foreground navigation for priority.

#### Scenario: Fill the initially visible thumbnail rows
- **WHEN** the reader opens an EPUB and remains on the first page with uncached rows visible in Page Thumbnails
- **THEN** the reading pane opens without waiting for thumbnails and the sidebar progressively fills in the visible rows, not just the current page

#### Scenario: Browse thumbnail entries for unloaded pages
- **WHEN** the reader scrolls only the thumbnail list to uncached rows whose chapters are outside the live reading window
- **THEN** those rows show “Page N” while pending and fill in from background renders that load only the content needed for the visible rows, without moving the reading pane, changing the current reading page, or mounting those chapters in the live reader

#### Scenario: Replace demand when rows leave view
- **WHEN** pages 1 and 2 have finished and the visible sidebar rows change from pages 1–5 to pages 20–25 before the remaining earlier jobs finish
- **THEN** pending jobs for pages 3–5 do not start, missing jobs for pages 20–25 become eligible, and compatible completed images remain reusable within the cache bounds
- **AND** a render already running for a row that leaves view is cancelled where possible, or its obsolete result is discarded without publishing or caching it
- **AND** rows that stay visible through a smaller scroll remain eligible without restarting useful work, and a selected row outside the visible area does not create demand

#### Scenario: Pause thumbnails when the list is not visible
- **WHEN** the reader switches to Contents, hides the thumbnail list, or closes or replaces the preview
- **THEN** pending work for that list is dropped and obsolete in-flight work does not publish to the sidebar

#### Scenario: Select an unloaded page from the thumbnail list
- **WHEN** the reader selects an unloaded page’s numbered entry or its thumbnail while background rendering is in progress
- **THEN** foreground navigation takes priority, loads and jumps to that page without waiting for thumbnail output, and the row shows a compatible thumbnail when available

#### Scenario: Reflect the current position after layout changes
- **WHEN** the reader scrolls the book, or the estimated page targets change because of reflow, resizing, zoom, or further measurement
- **THEN** the thumbnail list marks the same current page as the page indicator and does not show a thumbnail for a stale target or layout
- **AND** a change of appearance does not display or reuse images made for the previous appearance

#### Scenario: Continue after an individual thumbnail fails
- **WHEN** a visible thumbnail cannot be resolved or rendered within the background work limits
- **THEN** the row remains an actionable “Page N” placeholder, other visible rows can still receive images, and the live reader does not show an error from thumbnail work

#### Scenario: Step between pages while the thumbnail list has focus
- **WHEN** the host delivers an unmodified Up or Down arrow to the focused thumbnail list
- **THEN** the reader selects and jumps to the previous or next estimated page, loading it if needed, and stops at the first or last page without wrapping
