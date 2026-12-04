# Spec Delta

## ADDED Requirements

### Requirement: Register and show DjVu Quick Look previews
BookLook SHALL use its existing sandboxed preview extension to handle `.djvu` and `.djv` on macOS 14 or later and SHALL NOT bundle or register a DjVu file-thumbnail provider. The preview SHALL preserve Finder's handling of Space, Escape, and plain arrows.

#### Scenario: Preview a DjVu in Finder
- **WHEN** the user presses Space on a readable `.djvu` or `.djv` and macOS selects BookLook's preview extension
- **THEN** the Quick Look panel displays the DjVu reader and its in-preview page navigation

#### Scenario: Install without another DjVu app
- **WHEN** BookLook is installed and opened on a Mac with no other DjVu application providing a type declaration
- **THEN** both DjVu filename extensions are recognized for BookLook's preview registration without a BookLook file-thumbnail provider

#### Scenario: Finder owns preview dismissal and file navigation
- **WHEN** Finder uses Space, Escape, or a plain arrow during a DjVu preview
- **THEN** BookLook does not override Finder's normal handling of the key
