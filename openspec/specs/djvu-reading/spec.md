# djvu-reading Specification

## Purpose

Let readers browse the fixed pages of a local DjVu document in Quick Look and select embedded text where available.

## Requirements

### Requirement: Open DjVu documents with fixed page numbering
The reader SHALL open single-page and bundled multi-page DjVu files and expose their document order and one-based page numbers. The current page and exact total SHALL be available in the reader and SHALL NOT be recomputed from the viewport or zoom.

#### Scenario: Open standalone and bundled files
- **WHEN** the reader opens a standalone page or a bundled book, including one with mixed page sizes or rotated pages
- **THEN** it reports the actual page count and displays the first page in its document orientation if it can be rendered

#### Scenario: Resize or zoom
- **WHEN** a reader changes the viewport size or zoom while reading a page
- **THEN** the document total and the identity of the page being read do not change

### Requirement: Browse the entire DjVu with bounded rendering work
The reader SHALL expose a continuous vertical scroll range for all numbered pages. It SHALL render the first screen without decoding the whole document, prioritize pages near the viewport, and bound decoded pages, images, and associated text in memory rather than retain them across the book.

#### Scenario: Read a long book end to end
- **WHEN** the reader scrolls through a bundled book of at least 500 pages
- **THEN** the last page is reachable without a preview cutoff or memory growing with the number of pages visited

#### Scenario: Jump over unvisited pages
- **WHEN** the reader uses the scrollbar or another navigation control to reach a distant page
- **THEN** the target loads without decoding the pages between the starting position and target

#### Scenario: Measure pages during scrolling
- **WHEN** a page above the reading position acquires its actual dimensions
- **THEN** the current reading position stays anchored rather than jumping to another page

### Requirement: Navigate from the in-preview thumbnail sidebar
The reader SHALL provide a collapsible sidebar with a numbered row per document page. It SHALL render previews of visible sidebar rows on demand and jump to the selected page even before its thumbnail becomes available.

#### Scenario: Browse then select a far page
- **WHEN** the user scrolls the sidebar to a distant numbered row and selects it
- **THEN** browsing alone does not move the reading pane, and selecting the row jumps to that document page

#### Scenario: Collapse and reopen the sidebar
- **WHEN** the user hides and shows the sidebar while reading
- **THEN** the reading position is retained and the sidebar reflects the current document page

### Requirement: Navigate and zoom with standard preview controls
The reader SHALL support scrolling, Page Up/Down, Home/End, pinch and Command-Plus/Minus/Zero. Zoom SHALL retain the reading anchor and replace provisional scaled images with images rendered for the new scale. Preview controls SHALL follow system appearance without recoloring the scanned document.

#### Scenario: Zoom and reset in a scanned page
- **WHEN** the reader zooms into a page and then resets zoom
- **THEN** the same reading area stays anchored and detail is rendered at the settled zoom, up to the scan's available resolution

#### Scenario: Go to the document boundaries
- **WHEN** the reader presses Home or End
- **THEN** the scroll position moves to the start or the end of the document, respectively

### Requirement: Select and copy embedded DjVu text
The reader SHALL allow selection and standard Copy of available embedded text within a rendered page, aligned to the visible scan. A page without usable embedded text SHALL remain readable without synthesized text or OCR.

#### Scenario: Select text after rotation and zoom
- **WHEN** the user selects visible words on a zoomed or rotated page with embedded text
- **THEN** the selection aligns with the visible words and Copy returns their Unicode text in reading order

#### Scenario: View a scan without embedded text
- **WHEN** a page has no usable text layer
- **THEN** its image remains browsable and there is no selectable text for that page

### Requirement: Keep DjVu reads within the selected file
The reader SHALL render solely from the selected DjVu file. It SHALL NOT access external URLs or sibling files for indirect components. It SHALL identify unavailable pages and keep locally renderable pages accessible whenever the document index is readable.

#### Scenario: Indirect document refers to external components
- **WHEN** page data or shared components needed by an indirect DjVu are outside the selected file
- **THEN** the reader does not open them, shows a clear explanation for unavailable pages, and preserves their page numbers when known

### Requirement: Handle errors and replacement previews cleanly
The reader SHALL identify malformed, unreadable, or unrenderable DjVu content without a crash or hang. Closing or replacing the preview SHALL stop presentation of the old document, and late rendering or text results SHALL NOT replace the current preview.

#### Scenario: Open a malformed document
- **WHEN** the selected file cannot be opened as a DjVu document
- **THEN** the reader shows a clear error rather than leaving a loading or blank view

#### Scenario: Switch files during decoding
- **WHEN** the reader switches files while a DjVu render or text request is pending
- **THEN** only the replacement document's content or error is displayed

### Requirement: Keep page decoding failures local
When a numbered DjVu page cannot finish rendering, the reader SHALL show an error in that page's slot without losing the open document, page numbering, or reading position. Other pages SHALL remain navigable and renderable. A failure in a multi-page batch SHALL NOT mark successfully completed or unstarted pages as failed.

#### Scenario: A page exceeds the decoder memory budget
- **WHEN** rendering a page is stopped because its decode exceeds the memory budget
- **THEN** the reader shows **Page too big** with a memory explanation in that numbered page's slot, without automatically retrying it
- **AND** moving to another renderable page displays it in the same preview without reopening the document

#### Scenario: Decoder stops for an unknown reason
- **WHEN** decoding stops without a known memory-budget cause
- **THEN** that page shows **Couldn't render this page** rather than **Page too big**, and the rest of the document stays navigable

#### Scenario: A batch stops before its last page
- **WHEN** a worker is stopped after completing one page, while rendering another, and before starting a later page
- **THEN** the fully validated first page's result remains usable, the interrupted page's partial tiles are not published, and the later page remains eligible for rendering rather than inheriting the failure

### Requirement: Render DjVu viewport tiles in bounded page batches
The render pipeline SHALL accept a bounded, nonempty, ordered array of page jobs for the selected file. Each job SHALL render its requested tiles using one page decode and return a page-indexed outcome. The reader SHALL publish a page's newly requested tiles together only when the job completes successfully and the result is still relevant. Production requests SHALL contain exactly one page job.

#### Scenario: Fill several missing viewport tiles on one page
- **WHEN** the settled viewport needs multiple uncached tiles from one page
- **THEN** the reader submits those selected tiles in one page job and shows the completed group together, without starting a separate worker for each tile
- **AND** it retains usable provisional imagery while the group is pending

#### Scenario: Render an ordered array of pages
- **WHEN** the render pipeline is given a valid request for several pages of one document
- **THEN** one worker processes the jobs in request order, reusing the open document and releasing each decoded page before starting the next
- **AND** each completed outcome identifies the requested page and contains only its requested tile data or its error

#### Scenario: Reject a render request outside its limits
- **WHEN** a render request is empty, malformed, or exceeds its page, tile, geometry, or byte limits
- **THEN** it is rejected before decoding and does not allocate an unbounded reply

#### Scenario: Supersede a pending render
- **WHEN** a zoom, navigation change, or preview replacement makes a pending raster batch obsolete
- **THEN** obsolete work is cancelled or its results discarded, and it does not overwrite newly requested content
