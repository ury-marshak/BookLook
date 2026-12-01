# BookLook

BookLook is a local macOS Quick Look app. Phase 0 supplies placeholder previews and thumbnails for EPUB files; it does not render the book contents.

## Build

On an Apple Silicon Mac with Xcode and XcodeGen:

```sh
xcodegen generate
xcodebuild -scheme BookLook -configuration Debug -derivedDataPath ./build build
```

## Run the preview harness

From the repository root, launch `build/Build/Products/Debug/BookLook.app` once to initialize its App Sandbox container, then quit the setup window. The signed harness cannot read arbitrary CLI paths or write outside its sandbox. Stage a sample EPUB in the container and use absolute paths (macOS may change the app's working directory at launch):

```sh
app="$PWD/build/Build/Products/Debug/BookLook.app"
exe="$app/Contents/MacOS/BookLook"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook.XXXXXXXX")
cp /path/to/sample.epub "$work/"
input="$work/sample.epub"

"$exe" --open "$input"
"$exe" --snapshot "$input" --page 1 --out "$work/preview.png"
"$exe" --thumbnail "$input" --size 128 --out "$work/thumbnail.png"
```

Close the interactive window to return to the shell. Phase 0 has only page 1, and the thumbnail harness accepts sizes from 1 to 2048 pixels. The PNG commands report failures on standard error and return a nonzero status. The temporary directory contains local test copies and outputs; remove it when finished.

Each invocation reports its lifetime peak physical footprint to standard error. The development budgets are 100 MiB for `--open` and `--snapshot`, and 48 MiB for `--thumbnail`. These are harness thresholds, not macOS Quick Look limits. The interactive command reports on close or quit; PNG commands exit nonzero if the peak exceeds the budget or cannot be measured. A PNG may already have been written when the budget is checked.

In Debug builds, set `BOOKLOOK_TEST_BUDGET_BYTES=1` on a PNG command to exercise the over-budget path without allocating a large bitmap.
