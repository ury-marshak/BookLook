# quick-look-integration Specification

## Purpose

Define how BookLook integrates with macOS Quick Look for the file types it handles and helps users enable its extensions.

## Requirements

### Requirement: Register EPUB Quick Look extensions
BookLook SHALL provide a sandboxed Quick Look preview extension for `org.idpf.epub-container` on macOS 15 or later. It SHALL NOT bundle or register an EPUB file-thumbnail extension.

#### Scenario: Register from an installed host
- **WHEN** a developer installs BookLook in `~/Applications` and opens it
- **THEN** macOS lists the BookLook preview extension and does not list a BookLook file-thumbnail provider for EPUB

#### Scenario: Replace an earlier build that provided EPUB file thumbnails
- **WHEN** the prior BookLook install is replaced with the preview-only build and the app is opened
- **THEN** the replacement contains the preview extension and no thumbnail extension, and the old BookLook EPUB thumbnail provider is no longer registered

### Requirement: Explain how to enable extensions
BookLook SHALL display a setup window explaining how to enable its Quick Look extensions when launched normally.

#### Scenario: Open BookLook from Finder
- **WHEN** the user launches BookLook without harness arguments
- **THEN** its window directs the user to System Settings → General → Login Items & Extensions → Quick Look

### Requirement: Show EPUB content in Finder preview
The preview extension SHALL display the EPUB reader for a selected EPUB instead of the file metadata placeholder. The extension SHALL preserve Quick Look’s Space, Escape, and plain arrow handling, except for plain Up/Down events delivered to the focused Page Thumbnails list. The extension is not responsible for making Finder forward keys it handles itself.

#### Scenario: Preview an EPUB in Finder
- **WHEN** the user presses space on a readable EPUB in Finder and macOS selects the BookLook extension
- **THEN** the Quick Look panel displays the book's content and reading controls

#### Scenario: Preserve Quick Look keys regardless of sidebar focus
- **WHEN** the Quick Look panel displays the EPUB reader and receives Space, Escape, Left or Right
- **THEN** the extension does not override Finder’s normal behavior for the key

#### Scenario: Preserve Up and Down outside the thumbnail list
- **WHEN** Quick Look receives plain Up or Down and the Page Thumbnails list does not have keyboard focus
- **THEN** the extension does not override Finder’s normal behavior for the key

#### Scenario: Step between pages when Finder forwards a key
- **WHEN** Finder Quick Look forwards plain Up or Down to the focused Page Thumbnails list
- **THEN** the reader handles the delivered key as previous or next estimated-page navigation

### Requirement: Register and show DjVu Quick Look previews
BookLook SHALL use its existing sandboxed preview extension to handle `.djvu` and `.djv` on macOS 15 or later and SHALL NOT bundle or register a DjVu file-thumbnail provider. The preview SHALL preserve Finder's handling of Space, Escape, and plain arrows.

#### Scenario: Preview a DjVu in Finder
- **WHEN** the user presses Space on a readable `.djvu` or `.djv` and macOS selects BookLook's preview extension
- **THEN** the Quick Look panel displays the DjVu reader and its in-preview page navigation

#### Scenario: Install without another DjVu app
- **WHEN** BookLook is installed and opened on a Mac with no other DjVu application providing a type declaration
- **THEN** both DjVu filename extensions are recognized for BookLook's preview registration without a BookLook file-thumbnail provider

#### Scenario: Finder owns preview dismissal and file navigation
- **WHEN** Finder uses Space, Escape, or a plain arrow during a DjVu preview
- **THEN** BookLook does not override Finder's normal handling of the key
