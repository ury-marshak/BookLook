#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 1 ]] || { echo "usage: $0 <4200x4200-BGjp.djvu>" >&2; exit 2; }
exe="$PWD/build/Build/Products/Debug/BookLook.app/Contents/MacOS/BookLook"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-lifecycle.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp "$1" "$work/large.djvu"
head -c 11 "$work/large.djvu" > "$work/truncated.djvu"
"$exe" --djvu-worker-lifecycle-check "$work/large.djvu" "$work/truncated.djvu"
