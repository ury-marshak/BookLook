#!/bin/bash
# Validate the actual signed, nested products and exercise the host's XPC path.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "usage: $0 <sample.djvu> <expected-page-count>" >&2; exit 2; }
app="$PWD/build/Build/Products/Debug/BookLook.app"
kit="$app/Contents/Frameworks/BookLookKit.framework/BookLookKit"
preview="$app/Contents/PlugIns/BookLookPreview.appex"
host="$app/Contents/MacOS/BookLook"
service=BookLookDjVuService
worker=BookLookDjVuWorker
codesign --verify --deep --strict "$app"

check_entitlements() {
    local executable=$1 expected=$2 plist
    plist=$(codesign -d --entitlements - --xml "$executable" 2>/dev/null)
    [[ $(plutil -convert json -o - - <<< "$plist" | jq -cS .) == "$expected" ]]
}
check_no_decoder() {
    local symbols
    symbols=$(nm "$1")
    if grep -q -E '(_bl_djvu_|_ddjvu_|_jpeg_CreateDecompress)' <<< "$symbols"; then
        echo "Unexpected static decoder linkage in $1" >&2
        return 1
    fi
}
for binary in "$host" "$kit" "$preview/Contents/MacOS/BookLookPreview"; do
    vtool -show-build "$binary" | grep -E 'minos +15[.]0$'
done
check_no_decoder "$host"
check_no_decoder "$kit"
check_no_decoder "$preview/Contents/MacOS/BookLookPreview"
for container in "$app" "$preview"; do
    bundle="$container/Contents/XPCServices/$service.xpc"
    codesign --verify --strict "$bundle"
    check_entitlements "$bundle" '{"com.apple.security.app-sandbox":true}'
    check_entitlements "$bundle/Contents/MacOS/$worker" \
        '{"com.apple.security.app-sandbox":true,"com.apple.security.inherit":true}'
    for binary in "$bundle/Contents/MacOS/$service" "$bundle/Contents/MacOS/$worker"; do
        [[ $(lipo -archs "$binary") == arm64 ]]
        vtool -show-build "$binary" | grep -E 'minos +15[.]0$'
        otool -L "$binary" | awk 'NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// { print; bad=1 } END { exit bad }'
    done
    check_no_decoder "$bundle/Contents/MacOS/$service"
    symbols=$(nm "$bundle/Contents/MacOS/$worker")
    grep -Eq ' [Tt] _bl_djvu_open$' <<< "$symbols"
done

work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-worker.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp "$1" "$work/sample.djvu"
result=$("$host" --djvu-worker-check "$work/sample.djvu")
printf '%s\n' "$result"
[[ $result == "pages=$2 reaped-workers="* ]]
