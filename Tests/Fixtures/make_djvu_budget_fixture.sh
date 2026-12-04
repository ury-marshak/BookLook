#!/bin/bash
# Generates a two-page book: a legacy JPEG scan that crosses the decoder budget,
# followed by an ordinary, independently renderable page. Does not open the book.
set -euo pipefail
[[ $# == 1 ]] || { echo "usage: $0 <output.djvu>" >&2; exit 2; }
[[ ! -e $1 ]] || { echo "Output already exists: $1" >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
# Stream rows so generating the fixture does not need a full RGB bitmap in RAM.
python3 - <<'PY' | cjpeg -quality 75 > "$work/large.jpg"
import sys
size = 16000
out = sys.stdout.buffer
out.write(f"P6\n{size} {size}\n255\n".encode())
row = bytes((20, 60, 160)) * (size // 2) + bytes((220, 170, 60)) * (size // 2)
for _ in range(size):
    out.write(row)
PY
djvumake "$work/oversized.djvu" INFO=16000,16000,600 BGjp="$work/large.jpg"
magick -size 480x640 xc:white -fill navy -gravity center -pointsize 40 \
    -font Helvetica -annotate 0 'Page 2 renders' "$work/normal.ppm"
c44 "$work/normal.ppm" "$work/normal.djvu"
djvm -c "$1" "$work/oversized.djvu" "$work/normal.djvu"
