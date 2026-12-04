#!/usr/bin/env python3
"""Refresh pinned codec source subsets from verified, unpacked upstream archives."""

import re
import shutil
import sys
from pathlib import Path


def jpeg_config(source, destination):
    """Expand the 3.2.1 CMake templates for macOS arm64, scalar libjpeg ABI 62."""
    values = dict(JPEG_LIB_VERSION=62, VERSION="3.2.1",
                  LIBJPEG_TURBO_VERSION_NUMBER=3002001, BUILD="BookLook",
                  HIDDEN='__attribute__((visibility("hidden")))',
                  INLINE="inline __attribute__((always_inline))", THREAD_LOCAL="__thread",
                  CMAKE_PROJECT_NAME="libjpeg-turbo", SIZE_T=8,
                  SIMD_ARCHITECTURE="NONE", COPYRIGHT_YEAR="1991-2026")
    enabled = {"C_ARITH_CODING_SUPPORTED", "D_ARITH_CODING_SUPPORTED", "HAVE_BUILTIN_CTZL"}
    for name in ("jconfig.h", "jconfigint.h", "jversion.h"):
        data = (source / (name + ".in")).read_text()
        data = re.sub(r"@(\w+)@", lambda m: str(values[m[1]]), data)
        data = re.sub(r"^#cmakedefine (\w+)(.*)$", lambda m:
                      f"#define {m[1]}{m[2]}" if m[1] in enabled else f"/* #undef {m[1]} */",
                      data, flags=re.M)
        (destination / name).write_text(data)


def stage(djvu, jpeg, config, output):
    root = output / "Sources" / "CDjVuCodec"
    d = root / "DjVuLibre"
    j = root / "LibJPEG"
    d.mkdir(parents=True, exist_ok=True)
    j.mkdir(parents=True, exist_ok=True)

    rules = (djvu / "libdjvu" / "Makefile.am").read_text()
    entries = re.search(r"^libdjvulibre_la_SOURCES = (.+?)(?=\n\n)", rules, flags=re.M | re.S)[1]
    entries += " " + re.search(r"^includes_HEADERS = (.+)$", rules, flags=re.M)[1]
    for name in re.findall(r"[\w]+\.(?:cpp|h)\b", entries):
        shutil.copyfile(djvu / "libdjvu" / name, d / name)
    data = config.read_text().replace("/* #undef HAVE_JPEG */", "#define HAVE_JPEG 1")
    assert "#define HAVE_JPEG 1" in data
    (d / "config.h").write_text(data)
    for name in ("COPYING", "COPYRIGHT"):
        shutil.copyfile(djvu / name, output / ("DjVuLibre-" + name))

    source = jpeg / "src"
    cmake = (jpeg / "CMakeLists.txt").read_text()
    paths = set(re.search(r"^set\(JPEG_SOURCES ([^)]+)\)", cmake, flags=re.M)[1].split())
    paths.update(f"src/{name}.c" for name in ("jaricom", "jcarith", "jdarith"))
    units = sorted(str(Path(name).relative_to("src")) for name in paths)
    for path in source.glob("*.h"):
        shutil.copyfile(path, j / path.name)
    files = {source / name for name in units}
    queue = list(files)
    for path in queue:
        for name in re.findall(r'^\s*#\s*include\s+"([^"]+\.c)"', path.read_text(), flags=re.M):
            included = (path.parent / name).resolve()
            if included not in files:
                files.add(included)
                queue.append(included)
    for path in sorted(files):
        target = j / path.relative_to(source)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, target)
    jpeg_config(source, j)
    for name in ("LICENSE.md", "README.ijg"):
        shutil.copyfile(jpeg / name, output / ("LibJPEG-" + name))
    print("\n".join(units))


if __name__ == "__main__":
    if len(sys.argv) != 4:
        raise SystemExit("usage: vendor_sources.py DJVULIBRE_SOURCE LIBJPEG_SOURCE DJVU_CONFIG_H")
    stage(*(Path(arg).resolve(strict=True) for arg in sys.argv[1:]), Path(__file__).resolve().parent)
