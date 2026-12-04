#!/bin/bash
# Verify the descriptor shim against prepared fixtures; see Vendor/DjVuCodec/README.md.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "usage: $0 <fixture-directory> <bundled-sample.djvu>" >&2; exit 2; }
fixture=$(cd "$1" && pwd -P)
sample=$2
work=$(mktemp -d "$PWD/build/check-djvu-descriptor.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
codec="$PWD/build/Build/Products/Debug/CDjVuCodec.o"
[[ -f "$codec" ]] || { echo 'Build BookLook in Debug first.' >&2; exit 1; }
clang=(xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=15.0 -Wall -Wextra -Werror)
"${clang[@]}" -I Vendor/DjVuCodec/Sources/CDjVuCodec/include Tests/Fixtures/djvu_decode_probe.c \
    "$codec" -lc++ -framework CoreFoundation -o "$work/probe"
"${clang[@]}" -dynamiclib Tests/Fixtures/djvu_read_trace.c -o "$work/trace.dylib"
run() {
    DYLD_INSERT_LIBRARIES="$work/trace.dylib" "$work/probe" "$@" > "$work/out" 2>&1 || {
        cat "$work/out"; return 1;
    }
    cat "$work/out"
    grep -q '^pread-bytes=[1-9][0-9]* end-offset=[1-9]' "$work/out"
}
run "$fixture/basic.djvu" 1
run "$fixture/jpeg.djvu" 1
# This local book contains Djbz and INCL; the first/last pages use bundled components.
run "$sample" 1
run "$sample" 0
test -r "$fixture/indirect/basic.djvu"
test -r "$fixture/indirect/jpeg.djvu"
for page in 1 2; do
    run "$fixture/indirect/index.djvu" "$page" --unavailable
    grep -Fxq "page=$page/2 unavailable" "$work/out"
    # Only the probe may open the selected index; the decoder must not open other files here.
    opens=$(awk -v dir="$work" '/^(open|fopen)\(/ && $0 != "open("dir")" && $0 != "open("dir"/Info.plist)"' "$work/out")
    [[ $opens == "open($fixture/indirect/index.djvu)" ]]
done
run "$fixture/large.djvu" 0
size=$(stat -f %z "$fixture/large.djvu")
read -r bytes end < <(sed -nE 's/^pread-bytes=([0-9]+) end-offset=([0-9]+)$/\1 \2/p' "$work/out")
(( size > 500 * 1024 * 1024 && end > size * 9 / 10 && bytes < 4 * 1024 * 1024 ))
grep -Fq 'page=1801/1801 ' "$work/out"
printf 'PASS: last-page cold read used %s of %s file bytes; indirect siblings were not opened.\n' "$bytes" "$size"
