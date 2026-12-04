# BookLook's static DjVu decoder

`BookLookDjVuWorker` alone links the local SwiftPM product `CDjVuCodec` on arm64 macOS 15 or later. The package compiles the decoder and JPEG codec as source; it does not use an installed library, build system, or command-line tool at build time. Only `Sources/CDjVuCodec/include/DjVuCodec.h` is exposed as an importable C header.

| Source archive | SHA-256 | License notices |
| --- | --- | --- |
| [DjVuLibre 3.5.30](https://downloads.sourceforge.net/djvu/djvulibre-3.5.30.tar.gz) | `ee5e457d4cfebe566f94b99e5e3d3cc7f5c79ddb741c2ac2ba2e456f00329644` | [COPYING](DjVuLibre-COPYING), [COPYRIGHT](DjVuLibre-COPYRIGHT) (GPL-2.0-or-later) |
| [libjpeg-turbo 3.2.1](https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.2.1/libjpeg-turbo-3.2.1.tar.gz) | `c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f` | [License](LibJPEG-LICENSE.md), [IJG notices](LibJPEG-README.ijg) |

The DjVuLibre archive itself reports `3.5.29` in its Autoconf files and version API. The verified archive digest is the source of truth, not that string. DjVuLibre enables pthreads and statically linked JPEG decoding; upstream GUI, tools, desktop integration and TIFF utilities are not included. The JPEG build uses ABI 62, enables arithmetic coding, and uses the portable scalar implementations. No binary blobs are vendored. The linked app is for personal use; distribution is not part of this project phase.

## Refreshing sources

1. Download the exact source archives above and verify both complete SHA-256 digests before extracting. Use a scratch directory such as `build/phase3-sources`.
2. In an empty build directory, run DjVuLibre's shipped `configure` with `--disable-desktopfiles --without-jpeg --disable-shared --enable-static`. Set `SDKROOT` to `$(xcrun --sdk macosx --show-sdk-path)`, `MACOSX_DEPLOYMENT_TARGET=15.0`, and use Xcode's Clang and Clang++. Do not supply Homebrew include/library paths. This produces the Darwin `config.h` without needing an installed JPEG library.
3. Run `python3 Vendor/DjVuCodec/vendor_sources.py DJVULIBRE_SOURCE LIBJPEG_SOURCE DJVU_CONFIG_H` from the repo. The script copies only library source and required notices, enables `HAVE_JPEG` in the DjVuLibre config, expands the JPEG headers for the static configuration, and prints the JPEG translation units to compare with `Package.swift`. If replacing sources later, stage separately and reapply any BookLook patches rather than overwriting them in place.
4. Regenerate and clean-build BookLook Debug, then run `bash Tests/Fixtures/check_djvu_worker.sh /path/to/bundled.djvu 544` (use the actual fixture page count). The check stages input in the initialized host container and verifies the nested signatures, deployment targets, codec linkage, and worker lifecycle. Run it on a plain build, not an `xcodebuild test` product: Xcode re-signs nested services with temporary test-only entitlements.

## BookLook changes to DjVuLibre

- `DataPool` can duplicate and `pread` a regular file descriptor without going
  through the library's pathname cache or growing its push-stream buffers.
  Bundled component slices are checked against the selected file's bounds.
- The private document constructor disables alternate path or stream opens.
  The decoder can use the selected file and its bundled slices, but never reads
  external components. Page metadata reads the original seekable slice instead
  of reconstructing a compressed page in memory.
- A successfully decoded `FORM:DJVU` whose only chunk is its 10-byte `INFO`
  renders as a white page. No-pixel results from other pages are still errors.

## Verify descriptor-only input

From the repo root after a Debug build, run:

```sh
sample=(samples/*.djvu)
env -u LIBRARY_PATH bash Tests/Fixtures/check_djvu_descriptor.sh \
  build/phase3-sources/fixtures "${sample[0]}"
```

The fixture directory contains `basic.djvu` (a standalone `c44` page),
`jpeg.djvu` (a small `djvumake` BGjp page), `indirect/index.djvu` and its
two readable siblings (from `djvm -c` then `djvmcvt -i`), and `large.djvu`.
To recreate the large fixture, use `c44` to encode a noisy RGB image
at sufficient quality to make a standalone page of at least 300 KiB,
hard-link it to 1,801 distinct page filenames, then use `djvm -c large.djvu`
with all the numbered filenames. The test renders the 544-page local book's
first and last pages as well, exercising bundled shared dictionaries. The
trace verifies the indirect index is the only document opened and tests
that a cold request seeks near the end of a >500 MiB file while reading
less than 4 MiB. It does not use the sandbox to enforce the read boundary.

## Reproduce the decoder memory check

After building the Debug scheme, run this from the repository root. `magick`
and `djvumake` are only fixture-generation tools; the build and probe do not
link their libraries.

```sh
dir="$PWD/build/Build/Products/Debug"
fixture="$PWD/build/phase3-sources"
mkdir -p "$fixture"
env -u LIBRARY_PATH xcrun --sdk macosx clang -mmacosx-version-min=15.0 \
  -I Vendor/DjVuCodec/Sources/CDjVuCodec/include Tests/Fixtures/djvu_decode_probe.c \
  "$dir/CDjVuCodec.o" -lc++ -framework CoreFoundation \
  -o "$fixture/decode-probe"
magick -limit thread 2 -size 4200x4200 gradient:navy-gold -strip \
  -sampling-factor 4:2:0 "$fixture/large-layer.jpg"
djvumake "$fixture/large-layer.djvu" INFO=4200,4200,600 \
  BGjp="$fixture/large-layer.jpg"
"$fixture/decode-probe" "$fixture/large-layer.djvu" 1
```

The probe renders 240 × 320 and reports peak footprint separately from
decode success. It leaves out the UI and is not evidence of a Quick Look pass.

To exercise the signed supervisor on that fixture, run:

```sh
bash Tests/Fixtures/check_djvu_lifecycle.sh "$fixture/large-layer.djvu"
```

Use a plain Debug build, not the temporarily re-signed XCTest product. The
check uses a real render of the large layer for cancellation and replacement;
the supervisor logs worker start and reap events under `local.booklook` /
`DjVuSupervisor` in Debug builds.

Run `bash Tests/Fixtures/check_djvu_memory.sh "$fixture/large-layer.djvu"`
with a distinct standalone page as the second argument for the signed budget
check. On this Mac the supervisor uses `proc_pidinfo` resident size with the
512 MiB threshold. The Debug check temporarily lowers the threshold for one
request and verifies same-session recovery; it does not allocate 512 MiB.
