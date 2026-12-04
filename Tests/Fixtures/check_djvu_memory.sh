#!/bin/bash
# Uses a low test threshold, not a large synthetic allocation.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "usage: $0 <large-layer.djvu> <distinct-standalone-page.djvu>" >&2; exit 2; }
exe="$PWD/build/Build/Products/Debug/BookLook.app/Contents/MacOS/BookLook"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-memory.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
djvm -c "$work/two-pages.djvu" "$1" "$2"
"$exe" --djvu-worker-memory-check "$work/two-pages.djvu"
