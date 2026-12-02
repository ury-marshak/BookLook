# Spec Delta

## ADDED Requirements

### Requirement: Write an estimated-page preview snapshot
The host SHALL accept `--snapshot <file> --page N --out <png>` and write a PNG of the requested position using the reader's one-based estimated pages at the default snapshot layout and zoom. It SHALL wait for the target content to render, and SHALL exit with a diagnostic rather than silently capture a loading or error screen if the requested content cannot be rendered.

#### Scenario: Capture start, middle, and end
- **WHEN** the host is asked for the first, a middle, or the final estimated page of a readable EPUB
- **THEN** it jumps to that position, waits for the target content, writes a nonblank PNG, and exits successfully

#### Scenario: Request a page outside the document estimate
- **WHEN** a snapshot asks for a page outside the supported range of the default-layout estimate
- **THEN** the command reports the accepted range, exits nonzero, and does not write a PNG

## MODIFIED Requirements

### Requirement: Open an interactive preview
The host SHALL accept `--open <file>` and display the same EPUB reader as the Quick Look extension in a normal app window.

#### Scenario: Open a readable EPUB
- **WHEN** the host runs with `--open <file>` for a readable ZIP or directory-package EPUB
- **THEN** a window shows the book's first screen and the same navigation and reading controls as the Quick Look preview

## REMOVED Requirements

### Requirement: Write a preview snapshot
**Reason**: Phase 1 replaces the one-page placeholder and its placeholder-specific scenarios with snapshots of the rendered book.
**Migration**: Keep using `--snapshot <file> --page N --out <png>`. Use `--page-count <file>` to get the estimated range for the default snapshot layout.
