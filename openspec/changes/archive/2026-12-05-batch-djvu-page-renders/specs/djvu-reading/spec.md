# Spec Delta

## ADDED Requirements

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

## MODIFIED Requirements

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
