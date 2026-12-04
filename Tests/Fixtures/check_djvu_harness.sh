#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "usage: $0 <544-page-bundle.djvu> <indirect-index.djvu>" >&2; exit 2; }
exe="$PWD/build/Build/Products/Debug/BookLook.app/Contents/MacOS/BookLook"
out="$PWD/build/djvu-harness"
mkdir -p "$out"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-harness.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp "$1" "$work/book.djvu"
cp "$1" "$work/book.djv"
cp "$2" "$work/indirect.djvu"
[[ $("$exe" --page-count "$work/book.djvu") == 544 ]]
[[ $("$exe" --page-count "$work/book.djv") == 544 ]]
for page in 1 272 520 544; do
    "$exe" --snapshot "$work/book.djv" --page "$page" --out "$work/page-$page.png"
    [[ $(magick "$work/page-$page.png" -format '%[fx:w*7 == h*10 && standard_deviation > 0.03]' info:) == 1 ]]
    cp "$work/page-$page.png" "$out/"
done
djvumake "$work/blank.djvu" INFO=320,480,300
"$exe" --snapshot "$work/blank.djvu" --page 1 --out "$work/blank.png"
[[ $(magick "$work/blank.png" -format '%[fx:minima == 1]' info:) == 1 ]]
expect_error() {
    local message=$1 output=$2; shift 2
    if "$@" > "$work/stdout" 2> "$work/stderr"; then
        echo "Unexpected command success: $*" >&2
        exit 1
    fi
    grep -F "$message" "$work/stderr"
    [[ ! -e "$output" ]]
}
expect_error 'outside the selected DjVu file' "$work/indirect.png" \
    "$exe" --snapshot "$work/indirect.djvu" --page 1 --out "$work/indirect.png"
expect_error 'accepted pages: 1...544' "$work/bounds.png" \
    "$exe" --snapshot "$work/book.djvu" --page 545 --out "$work/bounds.png"
expect_error 'Timed out waiting' "$work/timeout.png" \
    env BOOKLOOK_TEST_RENDER_TIMEOUT=1 "$exe" --snapshot "$work/book.djvu" --page 1 --out "$work/timeout.png"
expect_error 'Cannot write PNG' "$work/nonexistent/unwritable.png" \
    "$exe" --snapshot "$work/book.djvu" --page 1 --out "$work/nonexistent/unwritable.png"
expect_error 'Page too big' "$work/budget.png" \
    env BOOKLOOK_TEST_DJVU_BUDGET=1 "$exe" --snapshot "$work/book.djvu" --page 1 --out "$work/budget.png"
echo 'PASS: both suffixes, exact count, four scans, blank page, and five failure modes'
