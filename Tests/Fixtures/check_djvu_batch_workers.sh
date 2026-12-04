#!/bin/bash
# Exercise the signed Debug app's real XPC service and raster workers. Run serially.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 0 ]] || { echo "usage: $0 (requires an existing Debug build)" >&2; exit 2; }
app="$PWD/build/Build/Products/Debug/BookLook.app"
service="$app/Contents/XPCServices/BookLookDjVuService.xpc"
for tool in c44 djvm djvused ddjvu python3; do
    command -v "$tool" >/dev/null || { echo "Missing fixture tool: $tool" >&2; exit 1; }
done
[[ -x "$app/Contents/MacOS/BookLook" && -x "$service/Contents/MacOS/BookLookDjVuWorker" ]] || {
    echo 'Build BookLook in Debug first.' >&2; exit 1;
}
out=$(mktemp -d "$PWD/build/djvu-batch-workers.XXXXXXXX")
printf 'DjVu batch logs: %s\n' "$out"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app" > "$out/signature.log" 2>&1
container="$HOME/Library/Containers/local.booklook/Data/tmp"
mkdir -p "$container"
work=$(mktemp -d "$container/booklook-batch-workers.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT

(
    cd "$work"
    python3 - <<'PY'
from pathlib import Path

# Asymmetric, spatially varied color patterns; neither rotated tile is blank.
for page in range(4):
    pixels = bytes(component for y in range(96) for x in range(160) for component in (
        (x + 30 * page) % 256, (2 * y + 44 * page) % 256,
        (x // 3 + y + 57 * page) % 256,
    ))
    Path(f"page-{page}.ppm").write_bytes(b"P6\n160 96\n255\n" + pixels)
PY
    for page in 0 1 2 3; do c44 "page-$page.ppm" "page-$page.djvu"; done
    djvm -c bundled.djvu page-{0,1,2,3}.djvu
    djvused -s -e 'select 1; set-rotation 1' bundled.djvu
    mkdir indirect
    djvused -e 'save-indirect indirect/index.djvu' bundled.djvu
    for page in 0 1 2 3; do
        test -r "indirect/page-$page.djvu"
        # Confirm the index and its external components really render with pathname access.
        ddjvu -format=ppm -page="$((page + 1))" indirect/index.djvu /dev/null
    done
) > "$out/fixtures.log" 2>&1

python3 - "$app" "$service" "$work" "$out" <<'PY' | tee "$out/results.tsv"
from pathlib import Path
import os
import re
import subprocess
import sys
import time

app, service, work, out = map(Path, sys.argv[1:])
process_log = out / "processes.log"
host_log = out / "host.log"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


# Read both sides of the XPC boundary; the worker also emits the actual codec
# open/decode/hold notices. Scope lifecycle checks to the supervisor identified
# by the signed bundle path and a PID returned to this exact host instance.
def events():
    pattern = re.compile(r"\b(BookLookDjVuService|BookLookDjVuWorker)\[(\d+):[^\]]+\].*?\] (.*)$")
    return [(m[1], int(m[2]), m[3]) for line in process_log.read_text(errors="replace").splitlines()
            if (m := pattern.search(line))]


def markers():
    return [(label, int(pid)) for label, pid in re.findall(
        r"^batch-check ([\w-]+) ([1-9]\d*)$", host_log.read_text(errors="replace"), re.M)]


def supervisors(trace, pid):
    return {source for name, source, message in trace if name == "BookLookDjVuService"
            and re.fullmatch(rf"reaped worker {pid} status=\d+ bundle={re.escape(str(service))}", message)}


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


predicate = 'subsystem == "local.booklook" AND (category == "DjVuSupervisor" OR category == "DjVuRaster")'
with process_log.open("w") as log, host_log.open("w") as output:
    stream = subprocess.Popen(["/usr/bin/log", "stream", "--style", "compact", "--level", "debug",
                               "--color", "none", "--predicate", predicate], stdout=log, stderr=subprocess.STDOUT)
    host = None
    try:
        # Give logd time to register the stream before the first short worker.
        time.sleep(1)
        require(stream.poll() is None, "Could not start unified log stream")
        env = {k: v for k, v in os.environ.items() if not k.startswith("BOOKLOOK_TEST_")}
        host = subprocess.Popen([app / "Contents/MacOS/BookLook", "--djvu-batch-worker-check",
                                 work / "bundled.djvu", work / "indirect/index.djvu"],
                                stdout=output, stderr=subprocess.STDOUT, env=env)
        gate_pid = None
        deadline = time.monotonic() + 60
        while host.poll() is None:
            require(time.monotonic() < deadline, "Signed DjVu batch harness timed out")
            require(stream.poll() is None, "Unified log stream stopped early")
            if gate_pid is None:
                prior = dict(markers()).get("hold-after")
                if prior is not None:
                    trace = events()
                    owners = supervisors(trace, prior)
                    if len(owners) == 1:
                        owner = next(iter(owners))
                        seen_prior = False
                        for name, source, message in trace:
                            if name != "BookLookDjVuService" or source != owner:
                                continue
                            if message.startswith(f"reaped worker {prior} "):
                                seen_prior = True
                            if seen_prior and (m := re.fullmatch(r"started worker (\d+)", message)):
                                pid = int(m[1])
                                if ("BookLookDjVuWorker", pid, "DjVu raster batch holding page 0") in trace:
                                    ready = work / "batch-hold-ready"
                                    tmp = ready.with_suffix(".tmp")
                                    tmp.write_text(f"{pid}\n")
                                    tmp.replace(ready)
                                    gate_pid = pid
                                break
            time.sleep(0.025)
        require(host.returncode == 0, f"Signed host failed ({host.returncode}); see {host_log}")
        require(gate_pid is not None, "Cancellation gate was never released by a held second page")
        # Reap is logged before the reply, but logd may deliver it asynchronously.
        final_pid = dict(markers()).get("hold-recovery")
        require(final_pid is not None, "Missing final recovery PID")
        deadline = time.monotonic() + 5
        while not supervisors(events(), final_pid):
            require(stream.poll() is None, "Unified log stream stopped before validation")
            require(time.monotonic() < deadline, f"Missing final recovery reap for PID {final_pid}")
            time.sleep(0.025)
    finally:
        if host is not None:
            stop(host)
        stop(stream)

# Columns: harness marker, pages acknowledged by this worker, actual decode starts,
# expected waitpid status. Budget may stop before the second codec call starts.
expected = []
for page, count in ((3, 1), (0, 2), (2, 1)):
    for tile in range(count):
        for repeat in ("a", "b"):
            expected.append((f"ref-{page}-{tile}-{repeat}", [page], [[page]], 0))
expected += [
    ("ordered", [3, 0, 2], [[3, 0, 2]], 0),
    ("unreadable", [3, 99, 2], [[3, 2]], 0),
    ("indirect", [3, 0, 2], [[]], 0),
    ("crash", [3, 0], [[3, 0]], 9),
    ("crash-recovery", [2], [[2]], 0),
    ("budget", [3, 0], [[3], [3, 0]], 9),
    ("budget-recovery", [2], [[2]], 0),
    ("timeout", [3, 0], [[3, 0]], 9),
    ("timeout-recovery", [2], [[2]], 0),
    ("hold", [3, 0], [[3, 0]], 9),
    ("hold-recovery", [2], [[2]], 0),
]
rows = markers()
require([label for label, _ in rows] == [row[0] for row in expected[:-2]] +
        ["hold-after", "hold", "hold-recovery"], "Missing, repeated, or out-of-order host markers")
require(rows[-3][1] == rows[-4][1] and rows[-2][1] == gate_pid, "Unexpected cancellation gate PIDs")
require("PASS: DjVu batch outcomes and pixels" in host_log.read_text().splitlines(), "Missing harness success marker")
pids = [pid for label, pid in rows if label != "hold-after"]
require(len(set(pids)) == len(pids), "A PID was reused across raster requests")
trace = events()
owners = set.union(*(supervisors(trace, pid) for pid in pids))
require(len(owners) == 1, "Expected one supervisor from the signed XPC bundle")
owner = owners.pop()
supervisor = [msg for name, source, msg in trace if name == "BookLookDjVuService" and source == owner]
lifecycle = [msg for msg in supervisor if msg.startswith(("started worker ", "reaped worker "))]
aux = re.fullmatch(r"started worker ([1-9]\d*)", lifecycle[0]) if lifecycle else None
require(aux and int(aux[1]) not in pids, "Missing the independent page-info worker")
serial = [f"started worker {aux[1]}", f"reaped worker {aux[1]} status=0 bundle={service}"]
for pid, (_, _, _, status) in zip(pids, expected):
    serial += [f"started worker {pid}", f"reaped worker {pid} status={status} bundle={service}"]
require(lifecycle == serial, "Worker started before reap, PID/status mismatch, or missing/extra lifecycle log")

print("request\tworker_pid\tdocument_opens\tpage_decodes\twait_status")
for pid, (label, pages, allowed_decodes, status) in zip(pids, expected):
    messages = [msg for name, source, msg in trace if name == "BookLookDjVuWorker" and source == pid]
    opens = messages.count("DjVu raster batch opened document")
    decodes = [int(m[1]) for msg in messages if (m := re.fullmatch(r"DjVu raster batch started decode for page (\d+)", msg))]
    acknowledged = [int(m[1]) for msg in supervisor if (m := re.fullmatch(rf"worker {pid} raster page (\d+) started", msg))]
    require(opens == 1 and decodes in allowed_decodes and acknowledged == pages,
            f"{label} PID {pid}: expected one open and ordered pages, got opens={opens}, decodes={decodes}, starts={acknowledged}")
    if decodes:
        require(messages.index("DjVu raster batch opened document") < messages.index(f"DjVu raster batch started decode for page {decodes[0]}"),
                f"{label}: decode occurred before the document open")
    if label == "budget":
        hits = [int(m[1]) for msg in supervisor
                if (m := re.fullmatch(rf"worker {pid} exceeds budget: .+=([0-9]+) B budget=1 B", msg))]
        require(len(hits) == 1 and hits[0] > 1, f"Budget PID {pid} lacked a sample exceeding the forced budget")
    if label == "hold":
        require(messages.count("DjVu raster batch holding page 0") == 1, "Missing or repeated second-page hold")
    print(label, pid, opens, ",".join(map(str, decodes)) or "-", status, sep="\t")
PY
printf 'PASS: signed DjVu batch workers, ordered opens/decodes, and serial reaping\n'
