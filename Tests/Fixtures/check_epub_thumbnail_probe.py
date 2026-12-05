#!/usr/bin/env python3
"""Run the signed, offscreen EPUB pixel/selection probe in fresh LaunchServices instances."""
import ctypes as C
import os
from pathlib import Path
import re
import subprocess as S
import sys
from tempfile import TemporaryDirectory
import time
from zipfile import ZipFile

from make_epub import make_fixture

# Darwin sys/resource.h: RUSAGE_INFO_V4 is a 16-byte UUID followed by
# fixed-width fields. Use the physical ledger, not RSS or a sum of peaks.
class Usage(C.Structure):
    _fields_ = [('uuid', C.c_uint8 * 16), ('fields', C.c_uint64 * 35)]

proc = C.CDLL('/usr/lib/libproc.dylib').proc_pid_rusage
proc.argtypes = (C.c_int, C.c_int, C.c_void_p)
proc.restype = C.c_int


def coalition(pid):
    result = S.run(['/bin/launchctl', 'print', f'pid/{pid}'], capture_output=True, text=True)
    match = re.search(r'^\s*resource coalition = \{([^}]+)\}', result.stdout, re.M)
    if match:
        block = match[1]
        number = re.search(r'\bID = (\d+)', block)
        owner = re.search(r'\bbundle ID = (\S+)', block)
        if number and owner:
            return number[1], owner[1]
    return None


def processes():
    return [(int(pid), cmd) for line in S.check_output(['/bin/ps', '-U', str(os.getuid()), '-o', 'pid=,command='], text=True).splitlines()
            for pid, cmd in [line.strip().split(maxsplit=1)]]


def fixture(root, filename, marks=None):
    if marks is None:
        marks = {1: ('#f00', 'Probe selection'), 8: ('#00f', 'Probe destination')}
    with ZipFile(root / 'generated.epub') as base, ZipFile(filename, 'w') as output:
        for entry in base.infolist():
            chapter = re.fullmatch(r'EPUB/text/part-(\d+)\.xhtml', entry.filename)
            if chapter and int(chapter[1]) in marks:
                color, text = marks[int(chapter[1])]
                data = (f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Probe</title></head>'
                        f'<body><div style="height:1500px;background:{color}"><p>{text}</p></div></body></html>').encode()
            else:
                data = base.read(entry)
            output.writestr(entry, data)


def measure(app, executable, mode, book, log, ledger, replacement=None):
    host = None
    owner = None
    candidates = {}
    roles = set()
    log.touch(exist_ok=False)
    args = ['--epub-thumbnail-probe', str(book), f'--{mode}'] if replacement is None else [
        '--epub-sidebar-performance', str(book), str(replacement), f'--{mode}']
    launcher = S.Popen(['/usr/bin/open', '-n', '-g', '-W', '-o', str(log), '--stderr', str(log), '-a', str(app),
                        '--args', *args])
    try:
        deadline = time.monotonic() + 50
        while launcher.poll() is None and time.monotonic() < deadline:
            for pid, command in processes():
                if command.startswith(str(executable) + ' ') and ' '.join(args) in command:
                    if host is not None and pid != host:
                        raise RuntimeError('Ambiguous harness PID')
                    host = pid
                    if owner is None:
                        owner = coalition(pid)
                        if owner and owner[1] != 'local.booklook':
                            raise RuntimeError(f'Unexpected host coalition owner: {owner}')
                    candidates[pid] = 'BookLook'
                elif owner and pid not in candidates:
                    role = re.search(r'/MacOS/com\.apple\.WebKit\.(WebContent|Networking|GPU)\b', command)
                    if role and coalition(pid) == owner:
                        candidates[pid] = role[1]
            for pid, role in candidates.items():
                usage = Usage()
                if not proc(pid, 4, C.byref(usage)):
                    roles.add(role)
                    print(time.monotonic_ns(), owner[0] if owner else '-', pid, role, usage.fields[8],
                          usage.fields[7], usage.fields[28], sep='\t', file=ledger)
            time.sleep(0.04)
        if launcher.poll() is None:
            raise RuntimeError('LaunchServices wait exceeded the probe timeout')
    finally:
        if launcher.poll() is None:
            launcher.terminate()
            launcher.wait(timeout=3)
    output = log.read_text(errors='replace')
    if 'PASS:' not in output or 'result=within budget' not in output or not owner or 'WebContent' not in roles:
        raise RuntimeError(f'Pixel, ledger or attribution check failed: {log}; owner={owner}, roles={roles}')


def main(app, out, sidebar=False):
    app, out = Path(app).resolve(), Path(out).resolve()
    executable = app / 'Contents/MacOS/BookLook'
    out.mkdir()
    S.run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)], check=True)
    container_tmp = Path.home() / 'Library/Containers/local.booklook/Data/tmp'
    with TemporaryDirectory(prefix='epub-thumb-probe.', dir=container_tmp) as temp:
        path = Path(temp)
        make_fixture(path, 320 if sidebar else 8, 24, None)
        for run in range(1, 4):
            for mode in (('baseline', 'browse', 'resize') if sidebar else ('baseline', 'capture')):
                title = f'{mode}-{run}'
                book = path / f'{title}.epub'
                fixture(path, book)
                replacement = None
                if sidebar:
                    replacement = path / f'{title}-replacement.epub'
                    fixture(path, replacement, {1: ('#00f', 'Replacement')})
                with (out / f'{title}.tsv').open('x') as ledger:
                    print('monotonic_ns\tcoalition\tpid\trole\tstart_abstime\tphysical_bytes\tpeak_bytes', file=ledger)
                    measure(app, executable, mode, book, out / f'{title}.log', ledger, replacement)


if __name__ == '__main__':
    if len(sys.argv) not in (3, 4) or (len(sys.argv) == 4 and sys.argv[3] != '--sidebar'):
        raise SystemExit('Usage: python3 check_epub_thumbnail_probe.py <signed BookLook.app> <new output directory> [--sidebar]')
    main(*sys.argv[1:3], sidebar=len(sys.argv) == 4)
