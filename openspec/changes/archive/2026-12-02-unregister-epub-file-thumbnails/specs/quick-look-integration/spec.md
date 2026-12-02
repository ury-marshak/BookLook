# Spec Delta

## MODIFIED Requirements

### Requirement: Register EPUB Quick Look extensions
BookLook SHALL provide a sandboxed Quick Look preview extension for `org.idpf.epub-container` on macOS 14 or later. It SHALL NOT bundle or register an EPUB file-thumbnail extension.

#### Scenario: Register from an installed host
- **WHEN** a developer installs BookLook in `~/Applications` and opens it
- **THEN** macOS lists the BookLook preview extension and does not list a BookLook file-thumbnail provider for EPUB

#### Scenario: Replace an earlier build that provided EPUB file thumbnails
- **WHEN** the prior BookLook install is replaced with the preview-only build and the app is opened
- **THEN** the replacement contains the preview extension and no thumbnail extension, and the old BookLook EPUB thumbnail provider is no longer registered

## REMOVED Requirements

### Requirement: Supply an EPUB thumbnail placeholder
**Reason**: BookLook no longer supplies file thumbnails for EPUBs to Finder. The Page Thumbnails sidebar inside the preview remains part of the reader.
**Migration**: Reinstall the preview-only BookLook; macOS or other providers supply any Finder file thumbnails. Use Space to see the EPUB preview and its Page Thumbnails sidebar.
