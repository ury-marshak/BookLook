# Proposal

## Why

BookLook is needed for opening EPUBs with Space in Finder, not for decorating Finder's file icons or gallery. Skipping the planned cover renderer alone would leave the Phase 0 placeholder provider installed.

## What Changes

- **BREAKING** (Finder only): Stop bundling and registering BookLook's EPUB file-thumbnail extension. Finder can use generic icons or other providers. Do not implement the proposed EPUB cover renderer.
- Keep the EPUB Space-bar preview extension and its Page Thumbnails sidebar unchanged. Keep the existing local harness commands, including the standalone placeholder PNG command, which does not register any provider.
- Verify a replacement install no longer registers BookLook as an EPUB file-thumbnail provider. Leave Phase 3 untouched.

## Capabilities

### New Capabilities

### Modified Capabilities

- `quick-look-integration`: Register only the EPUB preview and remove the Finder thumbnail placeholder contract.
- `preview-harness`: Define thumbnail snapshots as standalone placeholder output rather than an output shared with an installed extension.

## Impact

- XcodeGen packaging, the now-unused thumbnail provider and plist, setup copy, and the registration check. No change to reader rendering, entitlement setup for the preview, or harness CLI behavior.
