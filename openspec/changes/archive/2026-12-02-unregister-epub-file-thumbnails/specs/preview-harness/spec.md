# Spec Delta

## MODIFIED Requirements

### Requirement: Write a thumbnail snapshot
The host SHALL accept `--thumbnail <file> --size N --out <png>` and exit after writing a standalone placeholder PNG bounded by N pixels on each axis. This command does not depend on or register a Finder file-thumbnail extension.

#### Scenario: Capture thumbnails at representative Finder sizes
- **WHEN** the host runs the thumbnail command for a readable EPUB at 16, 128, or 512 pixels and with a writable output location
- **THEN** it writes a nonblank PNG within the requested bounds and exits successfully
