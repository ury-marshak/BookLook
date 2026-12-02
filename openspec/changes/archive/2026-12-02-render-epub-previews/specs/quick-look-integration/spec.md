# Spec Delta

## ADDED Requirements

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

## REMOVED Requirements

### Requirement: Show an EPUB preview placeholder
**Reason**: The Phase 0 metadata-only screen is replaced by the book reader.
**Migration**: Continue to press Space on an EPUB in Finder; BookLook now shows the EPUB content. Select a thumbnail to jump to its page. If Finder uses Up/Down to switch files, use thumbnail clicks or the interactive harness for keyboard page stepping. Finder file thumbnail placeholders are unchanged.
