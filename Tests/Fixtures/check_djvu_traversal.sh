#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "usage: $0 <544-page-bundle.djvu> <1801-page-bundle.djvu>" >&2; exit 2; }
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-traversal.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp "$1" "$work/book.djvu"
if ! cp -c "$2" "$work/large.djvu"; then cp "$2" "$work/large.djvu"; fi
exe="$PWD/build/Build/Products/Debug/BookLook.app/Contents/MacOS/BookLook"
"$exe" --djvu-traversal-check "$work/book.djvu" "$work/large.djvu"
