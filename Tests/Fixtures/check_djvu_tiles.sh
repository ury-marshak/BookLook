#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
exe="$PWD/build/Build/Products/Debug/BookLook.app/Contents/MacOS/BookLook"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-tiles.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
out="$PWD/build/djvu-reader-tiles"
mkdir -p "$out"
magick -size 2400x400 xc:red xc:blue -append "$work/stripes.ppm"
c44 "$work/stripes.ppm" "$work/stripe.djvu"
cp "$work/stripe.djvu" "$work/budget.djvu"
cp "$work/stripe.djvu" "$work/unknown.djvu"
djvm -c "$work/check.djvu" "$work/budget.djvu" "$work/stripe.djvu" "$work/unknown.djvu"
djvused "$work/check.djvu" -s -e 'select 2; set-rotation 2'
"$exe" --djvu-tiles-check "$work/check.djvu" "$work"
cp "$work/"*.png "$out/"
# Sampling the middle of each stripe verifies orientation and top-left row order.
orientation=$(magick "$out/rotated.png" -resize 800x560\! \
    -format '%[fx:p{400,60}.b > p{400,60}.r + 0.5 && p{400,208}.r > p{400,208}.b + 0.5]' info:)
[[ $orientation == 1 ]]
echo "PASS: rotated pixels and row order"
