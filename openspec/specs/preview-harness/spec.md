# preview-harness Specification

## Purpose

Let developers exercise BookLook preview and thumbnail rendering without depending on Finder or Quick Look registration.

## Requirements

### Requirement: Open an interactive preview
The host SHALL accept `--open <file>` and display the same EPUB reader as the Quick Look extension in a normal app window.

#### Scenario: Open a readable EPUB
- **WHEN** the host runs with `--open <file>` for a readable ZIP or directory-package EPUB
- **THEN** a window shows the book's first screen and the same navigation and reading controls as the Quick Look preview

### Requirement: Write an estimated-page preview snapshot
The host SHALL accept `--snapshot <file> --page N --out <png>` and write a PNG of the requested position using the reader's one-based estimated pages at the default snapshot layout and zoom. It SHALL wait for the target content to render, and SHALL exit with a diagnostic rather than silently capture a loading or error screen if the requested content cannot be rendered.

#### Scenario: Capture start, middle, and end
- **WHEN** the host is asked for the first, a middle, or the final estimated page of a readable EPUB
- **THEN** it jumps to that position, waits for the target content, writes a nonblank PNG, and exits successfully

#### Scenario: Request a page outside the document estimate
- **WHEN** a snapshot asks for a page outside the supported range of the default-layout estimate
- **THEN** the command reports the accepted range, exits nonzero, and does not write a PNG

### Requirement: Write a thumbnail snapshot
The host SHALL accept `--thumbnail <file> --size N --out <png>` and exit after writing a standalone placeholder PNG bounded by N pixels on each axis. This command does not depend on or register a Finder file-thumbnail extension.

#### Scenario: Capture thumbnails at representative Finder sizes
- **WHEN** the host runs the thumbnail command for a readable EPUB at 16, 128, or 512 pixels and with a writable output location
- **THEN** it writes a nonblank PNG within the requested bounds and exits successfully

### Requirement: Report harness errors
The harness SHALL report invalid arguments, inaccessible inputs, and output failures with actionable diagnostics rather than hanging, crashing, or reporting success.

#### Scenario: Command cannot complete
- **WHEN** an invocation uses invalid arguments or references an inaccessible input or unwritable PNG destination
- **THEN** it identifies the problem and exits nonzero

### Requirement: Report harness peak memory
The harness SHALL report its measured peak process memory and indicate whether it crossed the applicable development budget. The thumbnail budget SHALL be tighter than the preview budget. A PNG command that crosses its budget SHALL report the overrun and exit nonzero.

#### Scenario: Complete a harness run
- **WHEN** a PNG command completes or the user closes an interactive harness preview
- **THEN** the harness logs its mode, peak memory, applicable budget, and whether that budget was exceeded

#### Scenario: Detect a PNG command budget overrun
- **WHEN** a PNG command measures a peak above its applicable development budget
- **THEN** it emits a diagnostic and returns a nonzero exit status even if the PNG was written
