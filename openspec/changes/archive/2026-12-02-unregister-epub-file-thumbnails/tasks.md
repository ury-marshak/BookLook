# Tasks

## 1. Package the EPUB preview only

- [x] 1.1 Remove the `BookLookThumbnail` target and host dependency from `project.yml` and delete the unused provider and plist. Keep the shared placeholder for the local harness. Run `xcodegen generate`, a clean Debug build with `-derivedDataPath ./build`, and the XCTest suite. Inspect the signed bundle to confirm it contains `BookLookPreview.appex` and no `BookLookThumbnail.appex`.
- [x] 1.2 Update setup copy, `README.md`, and the current-scope and build-loop guidance in `AGENTS.md` to describe a single preview extension and the local-only harness thumbnail. Verify setup copy at ordinary app launch. Leave Phase 0/1 historical evidence and Phase 3 intact.

## 2. Verify a replacement install

- [x] 2.1 Run and inspect harness snapshots at the first, middle, far-jump, and last estimated pages of both EPUB samples and a large end-to-end memory smoke check. Confirm the local `--thumbnail` command still writes placeholder PNGs at 16, 128, and 512 px.
- [x] 2.2 Replace `~/Applications/BookLook.app` as a whole, launch it, and capture `pluginkit -m -v -i local.booklook.preview` and `pluginkit -m -v -i local.booklook.thumbnail` evidence: preview present at the installed path and old provider absent. Reset Quick Look caches, try the best-effort `qlmanage -p` smoke check, and record the results in `roadmap.md`. Stop before Phase 3.

Finder visual acceptance was closed by user decision without recording a pass. The remaining EPUB pagination question was conceptual and does not block this change.
