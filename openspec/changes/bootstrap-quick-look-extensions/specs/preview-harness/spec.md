# Spec Delta

## Purpose

Let developers exercise BookLook preview and thumbnail rendering without depending on Finder or Quick Look registration.

## ADDED Requirements

### Requirement: Open an interactive preview
The host SHALL accept `--open <file>` and display the same preview as the Quick Look extension in a normal app window.

#### Scenario: Open a readable EPUB
- **WHEN** the host runs with `--open <file>` for a readable EPUB
- **THEN** a window displays the BookLook preview placeholder for that file

### Requirement: Write a preview snapshot
The host SHALL accept `--snapshot <file> --page N --out <png>` and exit after writing a PNG of the requested preview. The Phase 0 placeholder has one page, numbered 1.

#### Scenario: Capture the placeholder page
- **WHEN** the host runs with `--snapshot <file> --page 1 --out <png>` for a readable EPUB and writable output location
- **THEN** it writes a nonblank PNG containing the preview placeholder and exits successfully

#### Scenario: Request a page not present in the placeholder
- **WHEN** a snapshot asks for any page other than 1 in Phase 0
- **THEN** the command reports that only page 1 is available, exits nonzero, and does not write a PNG

### Requirement: Write a thumbnail snapshot
The host SHALL accept `--thumbnail <file> --size N --out <png>` and exit after writing a PNG of the same thumbnail rendition used by the Quick Look extension, bounded by N pixels on each axis.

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
