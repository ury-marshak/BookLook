# epub-reading Specification

## Purpose

Let readers browse the complete contents of an EPUB locally in Quick Look, with the navigation and reading controls needed for long books.

## Requirements

### Requirement: Open EPUB packages
The reader SHALL open EPUB 2 and EPUB 3 documents from EPUB ZIP archives and directory packages. It SHALL follow the declared reading order and render local styles, images, and fonts referenced by that content.

#### Scenario: Read in spine order
- **WHEN** an EPUB's spine order differs from the order of archive entries
- **THEN** document content follows the spine order and resolves resources relative to their referring document or stylesheet

#### Scenario: Open an unpacked book
- **WHEN** the reader is given a readable directory package containing the same EPUB contents as a ZIP archive
- **THEN** the directory package supports the same reading and navigation behavior as the archive

### Requirement: Read the complete document with bounded working memory
The reader SHALL show the first screen without rendering the whole book. It SHALL present one vertical scroll range for the complete reading order, loading content near the current position and releasing distant rendered content and resources. It SHALL NOT impose a maximum number of chapters or a preview-page cutoff.

#### Scenario: Scroll through a long book
- **WHEN** the reader scrolls through a valid long EPUB from start to end
- **THEN** the last content is reachable and rendered content and resource memory stay bounded by the working window, not the number of sections visited

#### Scenario: Jump to unloaded content
- **WHEN** the reader drags the scrollbar into an unloaded part of the book
- **THEN** BookLook loads that area without rendering the intervening sections first

#### Scenario: Keep the viewport stable during measurement
- **WHEN** content above the viewport is loaded, evicted, or corrected from an estimated height
- **THEN** the current reading position stays anchored instead of visibly jumping

### Requirement: Keep navigation in the left sidebar
Interactive EPUB previews SHALL show an always-visible left sidebar next to a full-height reading pane, without a separate reader toolbar or a sidebar toggle. Contents and Page Thumbnails icons SHALL be fixed at the top; the estimated page indicator SHALL be fixed at the bottom. Only the list between them scrolls within the sidebar.

#### Scenario: Browse or switch sidebar modes
- **WHEN** the reader opens an interactive preview, scrolls the sidebar list, or switches sidebar modes
- **THEN** the sidebar stays visible, the mode icons and page indicator stay in place, and the reading pane retains the full preview height

### Requirement: Navigate using the table of contents
The reader SHALL provide a Contents mode in the sidebar using the EPUB 3 navigation document or the EPUB 2 NCX, preserving hierarchy. It SHALL mark the current location where an entry matches and jump to a selected section or fragment, including targets outside the loaded window. A book without a usable TOC SHALL remain readable.

#### Scenario: Jump in both directions
- **WHEN** the reader selects a later entry with a fragment and then an earlier entry
- **THEN** each jump loads and scrolls to the corresponding target, and the current marker updates

#### Scenario: Navigation document is absent or unusable
- **WHEN** a book has a readable spine but no usable table of contents
- **THEN** the reader can still reach the entire book by scrolling or using document navigation keys

### Requirement: Navigate using page thumbnails
The sidebar SHALL open in Page Thumbnails mode with one entry per estimated page, using the same estimate as the page indicator. Entries SHALL display a rendered thumbnail when available and “Page N” otherwise. Selecting either SHALL jump to that page. Thumbnail generation and retention SHALL stay bounded and SHALL NOT cause distant pages to load just to draw their thumbnails.

#### Scenario: Browse thumbnail entries for unloaded pages
- **WHEN** the reader scrolls the thumbnail list to a page outside the loaded window with no cached image
- **THEN** its entry shows “Page N” without loading its content

#### Scenario: Select an unloaded page from the thumbnail list
- **WHEN** the reader selects an unloaded page’s numbered entry
- **THEN** the reader loads and jumps to that page and displays its thumbnail once rendered

#### Scenario: Reflect the current position after layout changes
- **WHEN** the reader scrolls the book or its page estimate changes after zoom or resize
- **THEN** the thumbnail list marks the same current page as the page indicator and displays no stale thumbnail for a different page

#### Scenario: Step between pages while the thumbnail list has focus
- **WHEN** the host delivers an unmodified Up or Down arrow to the focused thumbnail list
- **THEN** the reader selects and jumps to the previous or next estimated page, loading it if needed, and stops at the first or last page without wrapping

### Requirement: Reuse page thumbnails during a preview
The reader SHALL keep a bounded temporary disk cache of rendered page thumbnails scoped to the active preview. Only images that match the current page target and layout SHALL be shown.

#### Scenario: Browse a previously rendered thumbnail in the same preview
- **WHEN** the reader browses to a compatible thumbnail still in the temporary cache after its image and chapter have been evicted from memory
- **THEN** the sidebar restores the image without moving the reading viewport or remounting that chapter

#### Scenario: Close the preview or switch books
- **WHEN** the reader closes the preview normally or switches to another file
- **THEN** the previous preview’s temporary cache is removed and its images are not carried to the new preview

### Requirement: Indicate estimated page and position
The reader SHALL show an estimated current page and total page count for the entire book. The estimate SHALL reflect the current layout and zoom and update on scrolling, jumping, or reflow.

#### Scenario: Reach document boundaries
- **WHEN** the reader visits the start and then the end of the book
- **THEN** the indicator reports page 1 and then the final estimated page, respectively

### Requirement: Navigate and zoom with standard reading controls
The reader SHALL accept Page Up/Down for viewport-sized steps, Home/End for book boundaries, and pinch and Command-Plus/Minus/Zero for text zoom and reset. Reflowable content SHALL reflow at the new zoom while keeping the reading position anchored.

#### Scenario: Change zoom in the middle of a chapter
- **WHEN** the reader increases zoom and then resets it
- **THEN** text reflows at each zoom level without returning the reader to the beginning of the book

### Requirement: Make text readable and selectable
The reader SHALL follow the system's light or dark appearance, normalize margins and line length for the viewport, and preserve readable book styling. It SHALL allow visible EPUB text to be selected and copied.

#### Scenario: Read and copy text after resizing
- **WHEN** the reader resizes Quick Look in dark appearance and selects book text
- **THEN** the text remains readable at the new size and the standard Copy command copies the selection

### Requirement: Keep book content offline and inert
The reader SHALL NOT execute scripts supplied by the EPUB, load external URLs, open other apps on book links, or expose files outside the selected EPUB. Internal chapter or fragment links SHALL stay within the reader.

#### Scenario: Book contains active markup and external references
- **WHEN** an EPUB contains scripts, event handlers, external assets, or a link outside the book
- **THEN** those scripts do not execute, external requests and navigation do not occur, and permitted local content remains readable

#### Scenario: A resource path points outside the book
- **WHEN** a book entry points to a sibling file, a package symlink that escapes the root, or a URL outside that document's resources
- **THEN** the reader does not serve or open the target

### Requirement: Handle unreadable EPUBs
The reader SHALL show a clear error for a malformed or unreadable package without hanging, crashing, or replacing the current document with content from a stale load.

#### Scenario: Malformed container or reading order
- **WHEN** the selected EPUB has no usable package document or reading order
- **THEN** the preview shows an error identifying the input as unreadable

#### Scenario: Switch files while loading
- **WHEN** the reader switches from an in-flight EPUB to another file
- **THEN** only the newly selected file's content or error appears
