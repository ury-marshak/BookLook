#!/usr/bin/env python3
"""Generate an original EPUB 3 fixture as both a ZIP and an unpacked package."""

import argparse
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo


OVERSIZED_HEADINGS = ("start", "quarter", "middle", "three-quarters", "end")


def oversized_body(name: str) -> str:
    chunks = []
    for index, heading in enumerate(OVERSIZED_HEADINGS):
        chunks.append(f'<h2 id="{heading}" class="mark">Oversized {heading.title()}</h2>')
        for step, direction in ((1, "Forward"), (-1, "Backward")):
            if 0 <= index + step < len(OVERSIZED_HEADINGS):
                target = OVERSIZED_HEADINGS[index + step]
                for prefix, kind in (("", "fragment"), (name, "relative")):
                    chunks.append(f'<p><a href="{prefix}#{target}">{direction} to {target} ({kind})</a></p>')
        if heading != "end":
            chunks.extend(
                f'<p class="fixture">Oversized passage {p:05d}. A red kite circled the hill while the '
                'river ran past the old mill. At dusk the lights came on along the narrow lane.</p>'
                for p in range(index * 7000 + 1, (index + 1) * 7000 + 1)
            )
    return "\n".join(chunks)


def make_fixture(
    directory: Path, count: int, paragraphs: int, remote: str | None,
    oversized: bool = False, oversized_sections: tuple[int, ...] = (),
) -> None:
    if oversized:
        count = 1
    directory.mkdir(parents=True, exist_ok=True)
    package = directory / "generated-directory.epub"
    assets = {
        "mimetype": "application/epub+zip",
        "META-INF/container.xml": """<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
          version="1.0"><rootfiles><rootfile full-path="EPUB/package.opf"
          media-type="application/oebps-package+xml"/></rootfiles></container>""",
        "EPUB/style/base.css": "@import url('colors.css'); a { text-decoration: underline; }",
        "EPUB/style/colors.css": "h1 { color: rgb(20, 75, 135); } .mark { font-weight: bold; }",
        "EPUB/art/marker.svg": """<svg xmlns="http://www.w3.org/2000/svg" width="120" height="24">
          <rect width="120" height="24" fill="#146548"/></svg>""",
    }
    if remote:
        assets["EPUB/style/colors.css"] += f"\n.fixture {{ background-image: url('{remote}/css'); }}"
    items, order = [], []
    for index in range(1, count + 1):
        name = f"part-{index}.xhtml"
        items.append(f'<item id="s{index}" href="text/{name}" media-type="application/xhtml+xml"/>')
        order.append(f'<itemref idref="s{index}"/>')
        next_index = min(index + 1, count)
        active = ""
        if index == 1 and remote:
            active = f"""<img alt="Remote marker" src="{remote}/img" onerror="document.body.remove()"/>
              <script>document.body.remove();</script><a href="{remote}/link">External link</a>"""
        body = oversized_body(name) if oversized or index in oversized_sections else "\n".join(
            f'<p class="fixture">Passage {p} in section {index}. A red kite circled the hill while the '
            'river ran past the old mill. At dusk the lights came on along the narrow lane.</p>'
            for p in range(1, paragraphs + 1)
        )
        assets[f"EPUB/text/{name}"] = f"""<html xmlns="http://www.w3.org/1999/xhtml"><head>
          <title>Section {index}</title><link rel="stylesheet" href="../style/base.css"/></head><body>
          <h1>Section {index} of {count}</h1><img alt="Local marker" src="../art/marker.svg"/>
          <a href="part-{next_index}.xhtml#target">Next section target</a>{active}{body}
          <h2 id="target" class="mark">Fragment target {index}</h2></body></html>"""
    if oversized:
        toc = "\n".join(
            f'<li><a href="text/part-1.xhtml#{heading}">Oversized {heading.title()}</a></li>'
            for heading in OVERSIZED_HEADINGS
        )
    else:
        toc = f"""<li><a href="text/part-1.xhtml">Start</a></li>
          <li><span>Far targets</span><ol><li><a href="text/part-{count}.xhtml#target">Last target</a></li></ol></li>"""
    assets["EPUB/nav.xhtml"] = f"""<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
      <head><title>Contents</title></head><body><nav epub:type="toc"><ol>{toc}</ol></nav></body></html>"""
    assets["EPUB/package.opf"] = f"""<package xmlns="http://www.idpf.org/2007/opf" version="3.0"
      unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="id">urn:booklook:fixture</dc:identifier><dc:title>BookLook Fixture</dc:title>
      <dc:language>en</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
      <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
      <item id="css" href="style/base.css" media-type="text/css"/>
      <item id="colors" href="style/colors.css" media-type="text/css"/>
      <item id="marker" href="art/marker.svg" media-type="image/svg+xml"/>{''.join(items)}</manifest>
      <spine>{''.join(order)}</spine></package>"""
    with ZipFile(directory / "generated.epub", "w") as archive:
        for name, content in assets.items():
            path = package / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")
            archive.writestr(ZipInfo(name), content, ZIP_STORED if name == "mimetype" else ZIP_DEFLATED)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="a new or empty output directory")
    parser.add_argument("--sections", type=int, default=300)
    parser.add_argument("--paragraphs", type=int, default=24)
    parser.add_argument("--remote", help="URL prefix of a local HTTP recorder for the offline check")
    parser.add_argument("--oversized", action="store_true",
                        help="generate one >4 MiB spine resource instead of the regular sections")
    parser.add_argument("--oversized-sections", metavar="N", type=int, nargs="+", default=(),
                        help="make the listed one-based sections >4 MiB without changing the spine order")
    args = parser.parse_args()
    if args.sections < 1 or args.paragraphs < 1:
        parser.error("sections and paragraphs must be positive")
    if args.oversized_sections and (args.oversized or any(
        index < 1 or index > args.sections for index in args.oversized_sections
    )):
        parser.error("--oversized-sections requires section numbers within --sections and cannot be combined with --oversized")
    if args.oversized and args.remote:
        parser.error("--oversized requires local assets only")
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("output directory is not empty")
    make_fixture(args.output, 1 if args.oversized else args.sections,
                 args.paragraphs, args.remote, args.oversized, tuple(args.oversized_sections))
