# Proposal

## Why

Before investing in EPUB or DjVu rendering, verify that macOS can register and invoke BookLook's sandboxed Quick Look extensions. A visible placeholder and a host harness let us distinguish extension registration and packaging problems from rendering problems.

## What Changes

- Add the macOS 14+ BookLook host app, BookLookKit shared framework, and view-based Quick Look preview and thumbnail extensions using Swift and XcodeGen. Use local ad-hoc signing and App Sandbox, with no external runtime dependencies.
- Register both extensions for `org.idpf.epub-container`. Use the file name, size, and “BookLook works” in the placeholder preview and thumbnail, scaled for the available space.
- Give the host app an extension setup window and a harness with `--open`, `--snapshot`, and `--thumbnail` modes. Exercise the shared placeholder rendering, generate PNGs, and report peak memory against development budgets.
- Verify a clean build, inspect harness output, install and launch from `~/Applications`, and confirm both extensions are registered. Stop for a Finder spacebar check before Phase 1.
- Out of scope: parsing or rendering book contents, real cover thumbnails, navigation and windowed loading, DjVu, and distribution signing.

## Capabilities

### New Capabilities

- `quick-look-integration`: BookLook's registration, host setup instructions, and initial Finder preview and thumbnail behavior.
- `preview-harness`: Interactive preview and PNG diagnostics outside Finder, including peak-memory reporting.

### Modified Capabilities

## Impact

Adds `project.yml`, the four target source and configuration sets, and verification for the host harness and Finder integration. It changes no existing product APIs or OpenSpec requirements. This is Phase 0 of [`roadmap.md`](../../../roadmap.md).
