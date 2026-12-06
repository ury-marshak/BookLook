# BookLook

BookLook provides a Space-bar Quick Look preview for EPUB and DjVu (`.djvu` and `.djv`) on Apple Silicon Macs. It does not supply Finder file thumbnails; the thumbnail sidebars are part of the preview.

Deployment minimum: macOS 15 Sequoia. Runtime verified on macOS 26.5.2; not yet tested on Sequoia.

## Build

On an Apple Silicon Mac with Xcode and XcodeGen:

```sh
xcodegen generate
xcodebuild -scheme BookLook -configuration Debug -derivedDataPath ./build build
```

Run the package and shared-reader XCTest suite with `xcodebuild -scheme BookLook -configuration Debug -derivedDataPath ./build test`. For the installed build, use `xcodebuild -scheme BookLook -configuration Debug -derivedDataPath ./build CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO clean build` to exclude Xcode’s extra debugging entitlement.

Install or replace the entire app in `~/Applications`, then open it once. Verify the preview with `pluginkit -m -v -i local.booklook.preview`. `pluginkit -m -v -i local.booklook.thumbnail` should return no matches; an older BookLook build supplied that extension.

## Run the preview harness

From the repository root, launch `build/Build/Products/Debug/BookLook.app` once to initialize its App Sandbox container, then quit the setup window. The signed harness cannot read arbitrary CLI paths or write outside its sandbox. Stage a sample EPUB in the container and use absolute paths (macOS may change the app's working directory at launch):

```sh
app="$PWD/build/Build/Products/Debug/BookLook.app"
exe="$app/Contents/MacOS/BookLook"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook.XXXXXXXX")
cp /path/to/sample.epub "$work/"
input="$work/sample.epub"

"$exe" --open "$input"
pages=$("$exe" --page-count "$input") || exit 1
middle=$(( (pages + 1) / 2 ))
far=$(( pages - pages / 10 ))
"$exe" --snapshot "$input" --page 1 --out "$work/first.png"
"$exe" --snapshot "$input" --page "$middle" --out "$work/middle.png"
"$exe" --snapshot "$input" --page "$pages" --out "$work/last.png"
"$exe" --snapshot "$input" --page "$far" --out "$work/far.png"
"$exe" --thumbnail "$input" --size 128 --out "$work/thumbnail.png"
```

Close the interactive window to return to the shell. `--open`, `--page-count`, and `--snapshot` also accept an unpacked EPUB directory staged in the same container. `--page-count` prints the reader's estimated count at the default snapshot layout and zoom. Snapshot pages are one-based estimates, not fixed print pages; the interactive estimate can change when the window is resized, zoom changes, or more content is measured. Each snapshot opens a fresh reader, waits for the requested position, and captures only the book area, not the sidebar or window chrome.

`--thumbnail` is a local harness command that writes the legacy filename-and-size placeholder. It does not use or register a Finder extension.

The book pane fills the preview height. The left sidebar is always visible in interactive previews and opens in Thumbnails mode. Use the list and grid icons at the top to switch between Contents and Thumbnails. The estimated page indicator (“1 of 130”) stays pinned below the scrolling list in either mode. Up/Down steps pages when Quick Look forwards those keys to the focused thumbnail list; if Finder keeps the keys, use thumbnail clicks or `--open`. Offscreen snapshots use a full-size book pane without the sidebar.

In Finder Quick Look, BookLook uses the same sizing calculation for EPUB and DjVu. The initial hint targets an outer window 90% of the estimated display height, with room for Finder’s toolbar and system UI. Wide books can reach a width limit first and open shorter. EPUB uses the declared local cover’s proportions or a default 2:3 reading pane if no usable ratio arrives within 250 ms. It limits the screen-aware request to the reader’s existing chapter width plus the sidebar; it does not insert or fit a cover page. DjVu uses the first page’s displayed proportions, including rotation, or leaves sizing to Finder if unavailable. If there is no usable display estimate, BookLook uses its fixed size policies. Finder can honor, adjust, or ignore the hint, including when switching books after a manual resize. The readers always follow the actual bounds. Standalone and snapshot defaults are unchanged.

The EPUB Page Thumbnails sidebar fills in visible rows in the background, even when you browse to an unloaded chapter without moving the reading pane. A numbered row can be clicked before its image is ready. Work for rows that scroll out of view is dropped, and reading and navigation take priority. The preview keeps up to 20 thumbnails in memory and 256 PNGs (8 MiB total) in a private temporary directory. Close or switch books to clear the cache; size, zoom, appearance and page-target changes invalidate incompatible images. This is separate from Finder file thumbnails.

Generate an EPUB 3 archive and matching unpacked book with `python3 Tests/Fixtures/make_epub.py "$work/generated" --sections 320`. Use either generated book with `--page-count` and `--snapshot`; no books are bundled in the repository.

Use `python3 Tests/Fixtures/make_epub.py "$work/oversized" --oversized` to generate an archive and matching directory with one 4.62 MB chapter, cross-window fragment links, and local assets. To test direct jumps past other long chapters, use `python3 Tests/Fixtures/make_epub.py "$work/multiple" --sections 8 --oversized-sections 2 4 8`. Oversized XHTML is split into temporary render windows on demand; visible thumbnail rows can stage their own bounded windows without staging them in the reader. Complex lists and tables can lose layout continuity at a window boundary.

### DjVu

Stage a `.djvu` or `.djv` in the same container and use `--open`, `--page-count`, and `--snapshot` as above. DjVu counts and snapshot targets are exact, one-based document pages. The numbered sidebar can be collapsed; click a row to jump even before its thumbnail has loaded. You can select and copy text where the scan has a hidden text layer.

Only data inside the selected DjVu file is available. An indirect index can show its page count, but its external page files are unavailable. A decoder that crosses the monitored 512 MiB worker budget is stopped, and only its page shows **Page too big**. Other decoder failures show a generic page error; navigating to another page starts a fresh worker. The 100 MiB preview target is separate from the worker budget.

Use `bash Tests/Fixtures/check_djvu_harness.sh <544-page-bundle.djvu> <indirect-index.djvu>` for signed Debug checks of both suffixes, snapshots, and error paths. `bash Tests/Fixtures/check_djvu_text.sh` and `bash Tests/Fixtures/check_djvu_tiles.sh` generate their own small fixtures. The scripts use local DjVu command-line utilities and ImageMagick for fixture preparation and inspection only. In a Debug `--snapshot` command, `BOOKLOOK_TEST_DJVU_BUDGET=1` exercises the worker-budget error and should leave no PNG.

For a manual Finder recovery check, run `bash Tests/Fixtures/make_djvu_budget_fixture.sh "$PWD/build/page-budget.djvu"` (requires `cjpeg`, `djvumake`, `djvm`, `c44`, and ImageMagick). The two-page book should show **Page too big** on page 1 and display the small scan on page 2 without closing Quick Look. The fixture is intentionally large when decoded; use the sandboxed BookLook preview to open it.

### Harness diagnostics

Inspect the first, middle, last, and far-jump PNGs for the expected book content. For failure checks, these commands should report a diagnostic on standard error and exit nonzero without writing a new PNG:

```sh
"$exe" --snapshot "$input" --page "$(( pages + 1 ))" --out "$work/bounds.png"
printf 'not an EPUB\n' > "$work/broken.epub"
"$exe" --snapshot "$work/broken.epub" --page 1 --out "$work/broken.png"
"$exe" --snapshot "$input" --page 1 --out "$work/missing-directory/unwritable.png"
BOOKLOOK_TEST_RENDER_TIMEOUT=1 "$exe" --snapshot "$input" --page 1 --out "$work/timeout.png"
```

The last command (Debug only) forces the timeout error path; normally the offscreen reader has 30 seconds to finish. Thumbnail sizes remain 1 to 2048 pixels. Remove the temporary directory when finished.

Each valid command reports the host process's lifetime peak physical footprint to standard error. The development budgets are 100 MiB for `--open`, `--snapshot`, and `--page-count`, and 48 MiB for `--thumbnail`. These are harness thresholds, not macOS Quick Look limits. `--open` reports on close or quit; the other commands exit nonzero if the peak exceeds the budget or cannot be measured. A PNG may already have been written when the budget is checked.

The host peak does not include WebKit subprocesses. For a long interactive run, identify the associated WebKit processes in Activity Monitor and measure their footprints separately (for example, `footprint <pid>` while the reader is open). Compare repeated passes through the book; a single subprocess measurement is not a lifetime peak.

In Debug builds, set `BOOKLOOK_TEST_BUDGET_BYTES=1` on a PNG command to exercise the over-budget path without allocating a large bitmap.

The preview and host have the client-network entitlement because macOS otherwise refused to start their sandboxed WebKit helper. The reader still blocks external book resources and navigation.
