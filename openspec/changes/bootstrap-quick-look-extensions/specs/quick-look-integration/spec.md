# Spec Delta

## Purpose

Define how BookLook integrates with macOS Quick Look for the file types it handles and helps users enable its extensions.

## ADDED Requirements

### Requirement: Register EPUB Quick Look extensions
BookLook SHALL provide sandboxed Quick Look preview and thumbnail extensions for `org.idpf.epub-container` on macOS 14 or later.

#### Scenario: Register from an installed host
- **WHEN** a developer installs BookLook in `~/Applications` and opens it
- **THEN** macOS lists the BookLook preview and thumbnail extensions under their respective Quick Look extension points

### Requirement: Explain how to enable extensions
BookLook SHALL display a setup window explaining how to enable its Quick Look extensions when launched normally.

#### Scenario: Open BookLook from Finder
- **WHEN** the user launches BookLook without harness arguments
- **THEN** its window directs the user to System Settings → General → Login Items & Extensions → Quick Look

### Requirement: Show an EPUB preview placeholder
The preview extension SHALL show a placeholder containing the EPUB's file name, file size, and “BookLook works” without parsing the book. It SHALL leave Finder's Quick Look keys to the system.

#### Scenario: Preview an EPUB in Finder
- **WHEN** the user presses space on a readable EPUB in Finder and macOS selects the BookLook extension
- **THEN** the Quick Look panel displays the placeholder for that file

#### Scenario: Close or navigate using Quick Look keys
- **WHEN** the Quick Look panel displays the BookLook placeholder and Finder receives space, Escape, or an arrow key
- **THEN** the extension does not override Finder's normal behavior for the key

### Requirement: Supply an EPUB thumbnail placeholder
The thumbnail extension SHALL supply a placeholder rendition using the file name, file size, and “BookLook works” without parsing the book. It SHALL fit the rendition to the requested bounds without requiring the text to be legible at icon sizes.

#### Scenario: Generate a thumbnail for Finder
- **WHEN** macOS requests a thumbnail rendition for a readable EPUB from BookLook
- **THEN** BookLook supplies a nonblank placeholder within the requested bounds, with the placeholder text visible at sizes that can accommodate it
