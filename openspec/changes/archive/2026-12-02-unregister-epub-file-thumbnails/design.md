# Design

## Context

`project.yml` embeds `BookLookPreview` and `BookLookThumbnail` separately. PlugInKit currently finds `local.booklook.thumbnail` inside `~/Applications/BookLook.app`. That extension's provider shares `PlaceholderThumbnail` with the host harness. The EPUB reader generates its in-preview page images independently.

## Goals / Non-Goals

**Goals:** Make the installed app preview-only and verify that updating from the Phase 0/1 bundle removes the old registration.

**Non-Goals:** Altering the preview reader, its sidebar, the harness CLI, other installed thumbnail providers, or the Phase 3 design.

## Decisions

- Remove the `BookLookThumbnail` dependency and target from XcodeGen, and retire its in-repo provider and plist. Changing Finder display preferences or disabling the extension locally instead would leave the unwanted provider in every new build.
- Keep `BookLookPreview`, its EPUB UTI claim, bundle ID, and signing unchanged. Keep `PlaceholderThumbnail` in `BookLookKit` solely for the existing CLI. Update the setup copy and docs to distinguish file icons from Page Thumbnails in the preview.
- Verify both the bundle and the installed registration. Use a fresh XcodeGen build to avoid a stale copied `.appex`, verify the signed bundle's `Contents/PlugIns`, and replace the installed app as a whole rather than overlaying it. Check the exact bundle IDs with PlugInKit; the thumbnail extension-point listing alone has missed the old registration before. If a stale registration persists, remove only the old BookLook thumbnail registration and recheck the installed preview.

## Risks / Trade-offs

- Finder may show generic icons, cached images, or thumbnails from another provider. Not supplying BookLook thumbnails does not mean suppressing all Finder thumbnails; the app bundle and PlugInKit are the acceptance evidence for BookLook's registration.
- macOS may select another preview provider. Use the harness and Quick Look smoke checks to isolate this from packaging, and obtain visual acceptance of the Space-bar preview and its sidebar in Finder.
