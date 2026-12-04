#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
exe="$PWD/build/Build/Products/Debug/BookLook.app/Contents/MacOS/BookLook"
out="$PWD/build/djvu-reader-text"
mkdir -p "$out"
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-text.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
(cd "$work"
python3 - <<'PY'
w, h = 240, 120
pixels = bytearray([255]) * (w * h)
for x0, y0, x1, y1 in [(20, 70, 60, 90), (90, 70, 145, 90), (35, 25, 85, 45)]:
    for y in range(y0, y1):
        for x in range(x0, x1):
            if min(x - x0, x1 - 1 - x, y - y0, y1 - 1 - y) < 2:
                pixels[(h - 1 - y) * w + x] = 0
with open('boxes.pgm', 'wb') as f:
    f.write(f'P5\n{w} {h}\n255\n'.encode('ascii'))
    f.write(pixels)
PY
c44 -dpi 100 boxes.pgm plain.djvu
cp plain.djvu text.djvu
cat > text.dsed <<'EOF'
select 1
set-txt
(page 0 0 240 120
  (line 20 70 145 90
    (word 20 70 60 90 "caf\303\251")
    (word 90 70 145 90 "\346\274\242\345\255\227"))
  (line 35 25 85 45
    (word 35 25 85 45 "\316\251mega")))
.
EOF
djvused -s -f text.dsed text.djvu
cp text.djvu rotated.djvu
djvused -s -e 'select 1; set-rotation 1' rotated.djvu
djvm -c selection.djvu text.djvu rotated.djvu plain.djvu
"$exe" --djvu-text-check "$work/selection.djvu" "$work"
cp text-*.png "$out/"
)
