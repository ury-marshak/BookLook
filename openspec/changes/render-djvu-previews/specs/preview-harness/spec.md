# Spec Delta

## MODIFIED Requirements

### Requirement: Open an interactive preview
The host SHALL accept `--open <file>` and display the same EPUB or DjVu reader as the Quick Look extension in a normal app window.

#### Scenario: Open a readable EPUB
- **WHEN** the host runs with `--open <file>` for a readable ZIP or directory-package EPUB
- **THEN** a window shows the book's first screen and the same navigation and reading controls as the Quick Look preview

#### Scenario: Open a readable DjVu
- **WHEN** the host runs with `--open <file>` for a readable `.djvu` or `.djv`
- **THEN** a window displays the DjVu reader with the same paging, zoom, and sidebar controls as the Quick Look preview

### Requirement: Write an estimated-page preview snapshot
For EPUB, the host SHALL accept `--snapshot <file> --page N --out <png>` and write a PNG of the requested position using the reader's one-based estimated pages at the default snapshot layout and zoom. It SHALL wait for the target content to render, and SHALL exit with a diagnostic rather than silently capture a loading or error screen if the requested content cannot be rendered.

#### Scenario: Capture start, middle, and end
- **WHEN** a snapshot asks for the first, a middle, or the final estimated page of a readable EPUB
- **THEN** it jumps to that position, waits for the target content, writes a nonblank PNG, and exits successfully

#### Scenario: Request a page outside the document estimate
- **WHEN** an EPUB snapshot asks for a page outside the supported range of the default-layout estimate
- **THEN** the command reports the accepted range, exits nonzero, and does not write a PNG

## ADDED Requirements

### Requirement: Count and snapshot fixed DjVu pages
For DjVu, `--page-count <file>` SHALL report the document's exact page count. `--snapshot <file> --page N --out <png>` SHALL write the specified one-based document page after rendering it to fit without cropping or sidebar chrome. The command SHALL fail with a diagnostic instead of capturing an unavailable, loading, or error view.

#### Scenario: Render the start, middle, far, or last DjVu page
- **WHEN** the host receives a snapshot request within the exact DjVu page range and the target page is readable
- **THEN** it renders that document page directly and writes a nonblank PNG, independent of how many other pages would fit in the viewport

#### Scenario: Ask for an invalid or unavailable DjVu page
- **WHEN** the requested page is out of range or cannot be rendered from the selected file
- **THEN** the command reports the valid range or the reason the page is unavailable, exits nonzero, and does not write a PNG
