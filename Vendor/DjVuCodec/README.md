# BookLook's static DjVu decoder

`BookLookKit` links the local SwiftPM product `CDjVuCodec` on arm64 macOS 14 or later. The package compiles the decoder and JPEG codec as source; it does not use an installed library, build system, or command-line tool at build time. Only `Sources/CDjVuCodec/include/DjVuCodec.h` is exposed as an importable C header.

| Source archive | SHA-256 | License notices |
| --- | --- | --- |
| [DjVuLibre 3.5.30](https://downloads.sourceforge.net/djvu/djvulibre-3.5.30.tar.gz) | `ee5e457d4cfebe566f94b99e5e3d3cc7f5c79ddb741c2ac2ba2e456f00329644` | [COPYING](DjVuLibre-COPYING), [COPYRIGHT](DjVuLibre-COPYRIGHT) (GPL-2.0-or-later) |
| [libjpeg-turbo 3.2.1](https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.1/libjpeg-turbo-3.2.1.tar.gz) | `c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f` | [License](LibJPEG-LICENSE.md), [IJG notices](LibJPEG-README.ijg) |

The DjVuLibre archive itself reports `3.5.29` in its Autoconf files and version API. The verified archive digest is the source of truth, not that string. DjVuLibre enables pthreads and statically linked JPEG decoding; upstream GUI, tools, desktop integration and TIFF utilities are not included. The JPEG build uses ABI 62, enables arithmetic coding, and uses the portable scalar implementations. No binary blobs are vendored. The linked app is for personal use; distribution is not part of this project phase.

## Refreshing sources

1. Download the exact source archives above and verify both complete SHA-256 digests before extracting. Use a scratch directory such as `build/phase3-sources`.
2. In an empty build directory, run DjVuLibre's shipped `configure` with `--disable-desktopfiles --without-jpeg --disable-shared --enable-static`. Set `SDKROOT` to `$(xcrun --sdk macosx --show-sdk-path)`, `MACOSX_DEPLOYMENT_TARGET=14.0`, and use Xcode's Clang and Clang++. Do not supply Homebrew include/library paths. This produces the Darwin `config.h` without needing an installed JPEG library.
3. Run `python3 Vendor/DjVuCodec/vendor_sources.py DJVULIBRE_SOURCE LIBJPEG_SOURCE DJVU_CONFIG_H` from the repo. The script copies only library source and required notices, enables `HAVE_JPEG` in the DjVuLibre config, expands the JPEG headers for the static configuration, and prints the JPEG translation units to compare with `Package.swift`. If replacing sources later, stage separately and reapply any BookLook patches rather than overwriting them in place.
4. Regenerate and build BookLook, then run `DjVuCodecTests`. Use `otool -L` on the linked framework to check that neither DjVu nor JPEG is a dynamic dependency, and `vtool -show-build` to check the macOS 14 deployment target.

## BookLook changes to DjVuLibre

- `DataPool` can duplicate and `pread` a regular file descriptor without going
  through the library's pathname cache or growing its push-stream buffers.
  Bundled component slices are checked against the selected file's bounds.
- The private document constructor disables alternate path or stream opens.
  The decoder can use the selected file and its bundled slices, but never reads
  external components. Page metadata reads the original seekable slice instead
  of reconstructing a compressed page in memory.

## Reproduce the decoder memory check

After building the Debug scheme, run this from the repository root. `magick`
and `djvumake` are only fixture-generation tools; the build and probe do not
link their libraries.

```sh
dir="$PWD/build/Build/Products/Debug"
fixture="$PWD/build/phase3-sources"
mkdir -p "$fixture"
env -u LIBRARY_PATH xcrun --sdk macosx clang -mmacosx-version-min=14.0 \
  -I Vendor/DjVuCodec/Sources/CDjVuCodec/include -F "$dir" \
  -framework BookLookKit -Wl,-rpath,"$dir" Tests/Fixtures/djvu_decode_probe.c \
  -o "$fixture/decode-probe"
magick -limit thread 2 -size 4200x4200 gradient:navy-gold -strip \
  -sampling-factor 4:2:0 "$fixture/large-layer.jpg"
djvumake "$fixture/large-layer.djvu" INFO=4200,4200,600 \
  BGjp="$fixture/large-layer.jpg"
"$fixture/decode-probe" "$fixture/large-layer.djvu" 1
```

The probe renders 240 × 320 and exits nonzero if its peak exceeds the 100 MiB
preview budget. It leaves out the UI and is not evidence of a Quick Look pass.
