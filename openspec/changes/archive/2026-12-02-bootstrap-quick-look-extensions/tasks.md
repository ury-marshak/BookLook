# Tasks

## 1. Project and packaging

- [x] 1.1 Add `project.yml`, the four target skeletons, and ignores for the generated Xcode project and `./build`; verify a clean tree needs only `xcodegen generate` and `xcodebuild -scheme BookLook -configuration Debug -derivedDataPath ./build build` to build the app.
- [x] 1.2 Configure App Sandbox, local ad-hoc signing, extension metadata for `org.idpf.epub-container`, and shared framework embedding; inspect the built app's `PlugIns`, `Frameworks`, signatures, entitlements, and app and extension runpaths to confirm the installed bundle is self-contained.

## 2. Shared placeholder and app UI

- [x] 2.1 Obtain a readable smoke-test EPUB in `samples/` (request one if still absent); verify macOS recognizes it as an EPUB before using it for Finder tests.
- [x] 2.2 Implement file metadata and the shared preview controller and thumbnail renderer in BookLookKit, then wire the two Quick Look entry points; verify the file name, size, and “BookLook works” with the smoke-test EPUB, and check that the thumbnail fits representative small and large bounds.
- [x] 2.3 Implement the host's normal launch window; launch without arguments and verify it shows where to enable the extensions in System Settings.

## 3. Host harness

- [x] 3.1 Implement `--open`, `--snapshot`, and `--thumbnail`, and document how to run them. Run the documented commands and inspect the interactive preview, page-1 PNG, and 16, 128, and 512 px thumbnail PNGs. Check that page 2, invalid size, missing input, and unwritable output each produce a diagnostic and nonzero exit.
- [x] 3.2 Add and document per-mode peak physical footprint budgets and reporting; verify the peak line on all three modes, including when the interactive window closes, and exercise the PNG over-budget path with a controlled test budget.

## 4. Installed Quick Look verification

- [x] 4.1 Regenerate and build, install `BookLook.app` in `~/Applications`, and launch it once. Check `pluginkit -m -v -p com.apple.quicklook.preview` and `pluginkit -m -v -p com.apple.quicklook.thumbnail` for the corresponding BookLook entries. Reset Quick Look and its cache and try `qlmanage -p` as a best-effort check, not as a substitute for Finder.
- [x] 4.2 Ask the user to press space on the smoke-test EPUB in Finder and confirm the “BookLook works” placeholder; check that normal Quick Look keys still work. Note any competing EPUB handler. Record Phase 0 checklist results in `roadmap.md` and stop before Phase 1.
