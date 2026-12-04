#!/bin/bash
# Signed comparison; run serially on an idle machine at the same backing scale. Set BOOKLOOK_PERF_MODE=page for the batched build.
# Usage: check_djvu_batch_performance.sh <signed BookLook.app> <544-page sample.djvu> <new output dir> [runs=3]
# Build the app before running. Nothing is installed or registered by this script.
set -euo pipefail
[[ $# == 3 || $# == 4 ]] || { sed -n '3p' "$0" >&2; exit 2; }
app=$(cd "$1" && pwd -P)
input=$2
out=$3
runs=${4:-3}
[[ $runs =~ ^[1-9][0-9]*$ ]] || { echo "Runs must be a positive integer." >&2; exit 2; }
mode=${BOOKLOOK_PERF_MODE:-tile}
[[ $mode == tile || $mode == page ]] || { echo "Expected BOOKLOOK_PERF_MODE=tile or page." >&2; exit 2; }
mkdir "$out"
exe="$app/Contents/MacOS/BookLook"
service="$app/Contents/XPCServices/BookLookDjVuService.xpc"
worker="$service/Contents/MacOS/BookLookDjVuWorker"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app" > "$out/signature.log" 2>&1
work=$(mktemp -d "$HOME/Library/Containers/local.booklook/Data/tmp/booklook-batch.XXXXXXXX")
logger=
cleanup() {
    if [[ -n $logger ]]; then kill "$logger" 2>/dev/null || true; wait "$logger" 2>/dev/null || true; fi
    rm -r -- "$work"
}
trap cleanup EXIT
cp "$input" "$work/book.djvu"
{
    sw_vers
    xcodebuild -version
    sysctl hw.model
    shasum -a 256 "$work/book.djvu" "$exe" "$service/Contents/MacOS/BookLookDjVuService" "$worker"
    printf 'runs=%s\ninput=%s\nmode=%s\n' "$runs" "$input" "$mode"
} > "$out/environment.txt"

for ((run=1; run<=runs; run++)); do
    # Capture both binaries on one clock. The latest reaps may arrive after the app exits.
    /usr/bin/log stream --style compact --level info --predicate \
        'subsystem == "local.booklook" AND (category == "DjVuMemory" OR category == "DjVuSupervisor" OR category == "DjVuBatchPerformance" OR category == "DjVuRaster")' \
        > "$out/processes-$run.log" 2>&1 &
    logger=$!
    sleep 1
    env -u BOOKLOOK_TEST_BUDGET_BYTES -u BOOKLOOK_TEST_RENDER_TIMEOUT -u BOOKLOOK_TEST_DJVU_BUDGET \
        "$exe" --djvu-batch-performance "$work/book.djvu" > "$out/host-$run.log" 2>&1 &
    host=$!
    wait "$host"
    sleep 1
    kill "$logger"
    wait "$logger" 2>/dev/null || true
    logger=
    printf '%s\n' "$host" > "$out/host-$run.pid"
done

# A normal reap alone does not prove a decode. Require a completed single-page
# viewport, paired starts/reaps, per-raster samples and the expected auxiliary
# jobs (count+info+OCR, info+OCR, then no OCR at the already visited zoom page).
# Baseline decodes are inferred from successful raster work; page mode also verifies native decode events.
python3 - "$out" "$service" "$runs" "$mode" <<'PY' | tee "$out/results.tsv"
from pathlib import Path
import re
import sys

out, bundle, runs, mode = Path(sys.argv[1]), sys.argv[2], int(sys.argv[3]), sys.argv[4]
phases = {"cold": 3, "far": 2, "zoom": 0}


def require(ok, message):
    if not ok:
        raise SystemExit(f"Run {run}: {message}")


print("run\tphase\tpage\tviewport\tbacking\traster_width\tfirst_ready_ms\tfirst_draw_ms\tfull_ready_ms"
      "\tfull_draw_ms\tworker_starts\traster_starts\tpage_decodes\tui_peak_physical_bytes"
      "\tsupervisor_peak_metric\tsupervisor_peak_bytes\tworker_peak_metric\tworker_peak_bytes")
for run in range(1, runs + 1):
    host = (out / f"host-{run}.pid").read_text().strip()
    lines = (out / f"processes-{run}.log").read_text().splitlines()
    ui = (out / f"host-{run}.log").read_text()
    peak = re.search(r"BookLook memory: mode=snapshot peak=(\d+) B", ui)
    require(peak, "missing host lifetime peak")
    services = {re.search(r"BookLookDjVuService\[(\d+):", line)[1] for line in lines
                if line.endswith(" bundle=" + bundle) and " reaped worker " in line}
    require(len(services) == 1, "expected exactly one supervisor from the signed bundle")
    service = services.pop()
    for phase, auxiliary in phases.items():
        bounds = [i for i, line in enumerate(lines) if f"BookLook[{host}:" in line
                  and any(line.endswith(f"] {marker} {phase}") for marker in ("begin", "end"))]
        require(len(bounds) == 2, f"missing or duplicate {phase} markers")
        events = "\n".join(line for line in lines[bounds[0] + 1:bounds[1]]
                           if f"BookLookDjVuService[{service}:" in line)
        starts = re.findall(r"\] started worker (\d+)", events)
        reaps = re.findall(r"\] reaped worker (\d+) status=0 bundle=" + re.escape(bundle) + r"$", events, re.M)
        workers = re.findall(r"\] worker (\d+) peak ([\w ]+)=(\d+) B", events)
        supervisor = re.findall(r"\] supervisor peak ([\w ]+)=(\d+) B", events)
        require(starts == reaps and len(set(starts)) == len(starts), f"incomplete/nonzero {phase} reaps")
        require(len(starts) == len(workers) + auxiliary
                and len({pid for pid, _, _ in workers}) == len(workers)
                and all(pid in starts for pid, _, _ in workers), f"incomplete {phase} worker evidence")
        if mode == "page":
            require(len(workers) == 1, f"expected one raster worker for {phase}")
            pid = workers[0][0]
            native = "\n".join(line for line in lines if f"BookLookDjVuWorker[{pid}:" in line)
            page = 0 if phase == "cold" else 542
            require(re.findall(r"started decode for page (\d+)", native) == [str(page)]
                    and native.count("DjVu raster batch opened document") == 1, f"wrong {phase} native decode/open count")
        else:
            require(len(workers) > 1, f"expected multiple per-tile workers for {phase}")
        require(len(supervisor) == len(workers), f"missing {phase} supervisor samples")
        worker_metrics = {metric for _, metric, _ in workers}
        supervisor_metrics = {metric for metric, _ in supervisor}
        require(len(worker_metrics) == len(supervisor_metrics) == 1, f"mixed {phase} memory metrics")
        rows = [line for line in ui.splitlines() if line.startswith(f"phase={phase} ")]
        require(len(rows) == 1, f"missing or duplicate {phase} timings")
        fields = dict(word.split("=", 1) for word in rows[0].split())
        print(run, phase, *(fields[k] for k in ("page", "viewport", "backing", "raster_width", "first_ready_ms",
              "first_draw_ms", "full_ready_ms", "full_draw_ms")), len(starts), len(workers), len(workers), peak[1],
              supervisor_metrics.pop(), max(int(value) for _, value in supervisor), worker_metrics.pop(),
              max(int(value) for _, _, value in workers), sep="\t")
PY
