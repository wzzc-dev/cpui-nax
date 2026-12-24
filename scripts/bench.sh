#!/usr/bin/env bash
# Measure cpui-nax against the upstream cpui performance claims and emit a
# JSON results file whose numbers all come from real runs on this machine.
#
# usage: scripts/bench.sh [output] [phase]
#   output  JSON path (default: benchmarks/results.json)
#   phase   free-form label stored in the JSON (default: run)
#
# What it measures (headless, FreeType text with 5x7 bitmap fallback):
#   - hello executable size (bytes) and peak RSS (/usr/bin/time -v)
#   - hello process wall time for `hello --png` (includes PNG encoding)
#   - hello startup split: process_start (bench.n `noop` wall clock),
#     setup + first frame + png_encode (bench.n `startup` mode, in-process
#     CLOCK_MONOTONIC), plus the bench-binary `startup` external wall clock
#   - first-frame render time inside the process (bench.n startup mode)
#   - idle RSS after one 800x600 frame (/proc/self/status VmRSS)
#   - hello full-frame time: median/mean/min of ctx.frame (200 frames, 20 warmup)
#   - 100k-row list scroll frame: median/mean/min (120 frames, 20 warmup)
#   - raw canvas raster micro-benchmark (clear + full fill_rect + text line)
#
# Builds use the pinned Nax toolchain via scripts/nax.sh. Requires python3.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="${1:-$ROOT/benchmarks/results.json}"
PHASE="${2:-run}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cd "$ROOT"

echo "== building examples/hello/hello.n =="
"$ROOT/scripts/build.sh" examples/hello/hello.n "$TMP/hello" || { echo "error: hello build failed" >&2; exit 1; }
echo "== building benchmarks/bench/bench.n =="
"$ROOT/scripts/build.sh" benchmarks/bench/bench.n "$TMP/bench" || { echo "error: bench build failed" >&2; exit 1; }

HELLO_BIN="$TMP/hello"
BENCH_BIN="$TMP/bench"
PNG="$TMP/hello.png"

# --- hello process startup (wall clock, includes PNG encoding) -------------
# Combined number, kept for backward compatibility.
STARTUP_RUNS=3
STARTUP_TMP="$TMP/startup_times"
: > "$STARTUP_TMP"
for _ in $(seq 1 "$STARTUP_RUNS"); do
    python3 -c '
import subprocess, sys, time
t0 = time.perf_counter()
subprocess.run(sys.argv[1:], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print(time.perf_counter() - t0)
' "$HELLO_BIN" --png "$PNG" >> "$STARTUP_TMP"
done

# --- bench binary startup split, all in the SAME binary --------------------
# process_start (runtime init + module load before main()) is measured
# externally with the bench.n `noop` entry point: it parses args and exits
# without touching UI/font/backend code, so its wall clock is the
# pre-main() cost. The `startup` run is timed externally the same way
# (startup_wall); process_start is reported directly from the noop
# median, not as a residue of hello's wall clock minus bench components
# (the two binaries differ, which produced a negative residue on the
# first attempt). In-process components (setup / first frame / png
# encode) are reported from the startup log below.
time_wall() {
    local out="$1"; shift
    python3 -c '
import subprocess, sys, time
t0 = time.perf_counter()
subprocess.run(sys.argv[1:], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print(time.perf_counter() - t0)
' "$@" >> "$out"
}
: > "$TMP/noop_times"; : > "$TMP/startup_wall_times"
for _ in $(seq 1 "$STARTUP_RUNS"); do
    time_wall "$TMP/noop_times" "$BENCH_BIN" noop
    time_wall "$TMP/startup_wall_times" "$BENCH_BIN" startup --png "$TMP/startup_wall.png"
done

# --- hello peak RSS via /usr/bin/time -v -----------------------------------
HELLO_TIME_LOG="$TMP/hello_time.log"
HELLO_PEAK_KIB=0
HELLO_ELAPSED=""
if command -v /usr/bin/time >/dev/null 2>&1; then
    /usr/bin/time -v "$HELLO_BIN" --png "$PNG" > /dev/null 2> "$HELLO_TIME_LOG" || true
    HELLO_PEAK_KIB="$(grep 'Maximum resident set size' "$HELLO_TIME_LOG" | sed -E 's/.*: +([0-9]+).*/\1/' || true)"
    HELLO_ELAPSED="$(grep 'Elapsed (wall clock)' "$HELLO_TIME_LOG" | sed -E 's/.*: +(.+)$/\1/' || true)"
    [[ "$HELLO_PEAK_KIB" =~ ^[0-9]+$ ]] || HELLO_PEAK_KIB=0
    # Never pass an empty expansion into the JSON assembly below: an empty
    # $HELLO_ELAPSED would silently drop one sys.argv slot and misalign
    # every later field (noop_tmp / startup_wall_tmp included).
    HELLO_ELAPSED="${HELLO_ELAPSED:-unknown}"
fi
# Same guard for the other scalar expansions, so a failed build/parse
# surfaces as a named empty value instead of a shifted argv.
OUTPUT="${OUTPUT:-$ROOT/benchmarks/results.json}"
PHASE="${PHASE:-run}"
HELLO_PEAK_KIB="${HELLO_PEAK_KIB:-0}"

# --- bench subcommands ------------------------------------------------------
run_bench() {
    local name="$1"; shift
    echo "== bench $name: $* =="
    "$BENCH_BIN" "$@" | tee "$TMP/$name.log"
    if grep -q 'error' "$TMP/$name.log"; then
        echo "error: bench $name reported an error" >&2
        exit 1
    fi
}

run_bench hello hello --frames 200 --warmup 20
run_bench list list --frames 120 --warmup 20
run_bench raster raster --frames 200 --warmup 20
run_bench idle idle --width 800 --height 600
run_bench startup startup --png "$TMP/startup.png"

# --- parallel comparison: same scenes with the row-band worker pool -------
# threads=1 is the serial path; threads=4 spawns 3 pooled workers plus the
# calling thread. Recorded under metrics.parallel_comparison.
run_bench hello_t1 hello --frames 200 --warmup 20 --threads 1
run_bench hello_t4 hello --frames 200 --warmup 20 --threads 4
run_bench raster_t1 raster --frames 200 --warmup 20 --threads 1
run_bench raster_t4 raster --frames 200 --warmup 20 --threads 4

# --- assemble JSON ----------------------------------------------------------
mkdir -p "$(dirname "$OUTPUT")"
python3 - "$OUTPUT" "$PHASE" "$ROOT" "$HELLO_BIN" "$TMP" "$HELLO_PEAK_KIB" "$HELLO_ELAPSED" "$STARTUP_TMP" "$TMP/noop_times" "$TMP/startup_wall_times" <<'PY'
import json, os, platform, re, subprocess, sys, datetime

# 10 expected arguments after the script name. Fail loudly with the actual
# argv instead of raising a bare ValueError on unpack (which made the
# earlier failure look like an arity bug in the heredoc).
if len(sys.argv) != 11:
    sys.stderr.write(f"bench.sh: expected 10 arguments, got {len(sys.argv) - 1}: {sys.argv[1:]!r}\n")
    sys.exit(2)
output, phase, root, hello_bin, tmp, hello_peak_kib, hello_elapsed, startup_tmp, noop_tmp, startup_wall_tmp = sys.argv[1:11]

def parse_kv(path, prefix):
    # Accumulate across ALL lines starting with prefix (later lines may add
    # extra detail fields, e.g. the list_scroll final_offset line). The
    # prefix may name a whole `key=` field (e.g. 'hello_parallel_workers=')
    # in which case the value follows the prefix on the same token.
    d = {}
    with open(path) as f:
        for line in f:
            if line.startswith(prefix):
                toks = line.strip().split()
                if prefix.endswith('=') and toks:
                    k, v = toks[0].split('=', 1)
                    try: d[k] = int(v)
                    except ValueError:
                        try: d[k] = float(v)
                        except ValueError: d[k] = v
                    toks = toks[1:]
                for tok in toks:
                    if '=' in tok:
                        k, v = tok.split('=', 1)
                        try: d[k] = int(v)
                        except ValueError:
                            try: d[k] = float(v)
                            except ValueError: d[k] = v
    return d

def git(*args):
    try:
        return subprocess.run(['git'] + list(args), cwd=root, capture_output=True, text=True).stdout.strip()
    except Exception:
        return ''

cpu_model = ''
try:
    with open('/proc/cpuinfo') as f:
        for line in f:
            if line.startswith('model name'):
                cpu_model = line.split(':', 1)[1].strip()
                break
except OSError:
    pass
mem_total_kib = 0
try:
    with open('/proc/meminfo') as f:
        for line in f:
            if line.startswith('MemTotal'):
                mem_total_kib = int(line.split()[1]); break
except OSError:
    pass

def read_ms(path):
    vals = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                vals.append(float(line) * 1000.0)
    vals.sort()
    return vals

startup_ms = read_ms(startup_tmp)
noop_ms = read_ms(noop_tmp)
startup_wall_ms = read_ms(startup_wall_tmp)

hello = parse_kv(os.path.join(tmp, 'hello.log'), 'hello_full ')
hello_static = parse_kv(os.path.join(tmp, 'hello.log'), 'hello_static ')
lst = parse_kv(os.path.join(tmp, 'list.log'), 'list_scroll ')
ras = parse_kv(os.path.join(tmp, 'raster.log'), 'raster ')
idle = parse_kv(os.path.join(tmp, 'idle.log'), 'idle ')
startup = parse_kv(os.path.join(tmp, 'startup.log'), 'startup ')
hello_idle = parse_kv(os.path.join(tmp, 'hello.log'), 'hello_idle ')
hello_t1 = parse_kv(os.path.join(tmp, 'hello_t1.log'), 'hello_full ')
hello_t4 = parse_kv(os.path.join(tmp, 'hello_t4.log'), 'hello_full ')
hello_t4_workers = parse_kv(os.path.join(tmp, 'hello_t4.log'), 'hello_parallel_workers=')
raster_t1 = parse_kv(os.path.join(tmp, 'raster_t1.log'), 'raster ')
raster_t4 = parse_kv(os.path.join(tmp, 'raster_t4.log'), 'raster ')
raster_t4_started = parse_kv(os.path.join(tmp, 'raster_t4.log'), 'raster_parallel_started=')

def verdict(measured, claim, unit, lower_is_better=True):
    if measured is None:
        return {"measured": None, "claim": claim, "unit": unit, "status": "no data"}
    ratio = (measured / claim) if claim else None
    ok = measured <= claim if lower_is_better else measured >= claim
    return {"measured": measured, "claim": claim, "unit": unit,
            "status": "PASS" if ok else "MISS",
            "ratio_vs_claim": round(ratio, 3) if ratio is not None else None}

results = {
    "tool": "scripts/bench.sh",
    "phase": phase,
    "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec='seconds'),
    "commit": git('rev-parse', 'HEAD'),
    "branch": git('rev-parse', '--abbrev-ref', 'HEAD'),
    "host": {
        "uname": platform.platform(),
        "cpu_model": cpu_model,
        "cpu_count": os.cpu_count(),
        "mem_total_kib": mem_total_kib,
    },
    "nax_version": "v0.7.4 (pinned via scripts/nax.sh)",
    "methodology": {
        "environment": "headless offscreen software rasterizer, FreeType text backend (5x7 bitmap fallback when static FreeType is unavailable), no GPU; parallel comparison uses the libuv row-band worker pool",
        "frame_timing": "libc CLOCK_MONOTONIC around context_t.frame() only; excludes PNG encoding",
        "hello_startup_combined": "python time.perf_counter around the hello process with --png; includes process startup, first frame and PNG encoding. Combined number only; not directly comparable to upstream's run-to-window-appearing (no PNG encode)",
        "process_start": "measured externally in the same bench binary: median wall clock of `bench noop` (main() parses args and exits, no UI/font/backend init) = runtime init + module load before main() can run. The in-process components below come from one `startup` run of the same binary; startup_wall_ms (median external wall of `bench startup --png`) minus setup_ns, first_frame_ns and png_encode_ns is reported as the cross-check residue (process_exit_and_write_ms), expected small in magnitude but noise-dominated (it subtracts one in-process run from a median of three external runs); a negative value means that in-process run was slower than the external median; the first attempt subtracted bench components from hello's wall clock, which produced a negative residue and was discarded",
        "first_frame_render": "bench.n startup mode: CLOCK_MONOTONIC around the first context_t.frame() call only",
        "png_encode": "bench.n startup mode: CLOCK_MONOTONIC around core.png_encode() only; file write excluded",
        "idle_rss": "bench.n reads /proc/self/status VmRSS after the frame is built and the framebuffer retained",
        "hello_peak_rss": "/usr/bin/time -v maximum resident set size for the hello --png process",
        "hello_frames": "200 measured frames after 20 warmup frames, 800x600; target.invalidate() before each frame forces a full repaint (background + all widgets), matching the upstream full-frame claim. The static variant (no invalidate) measures build/layout/damage only, since a static scene has no damage and painting is skipped",
        "list_frames": "120 measured frames after 20 warmup frames, pointer over the list viewport, +24px scroll per frame (100k rows, 10 visible rows)",
        "raster": "200 measured iterations after 20 warmup: canvas clear + full-screen fill_rect + one text line, 800x600",
        "parallel_comparison": "hello and raster rerun with --threads 1 (serial) and --threads 4 (3 pooled libuv worker threads plus the calling thread, row-band fill_rect only). hello is layout/text bound, so whole-frame time is expected to barely move; raster isolates the fill cost.",
    },
    "upstream_claims": {
        "idle_rss_800x600_mb": 28,
        "hello_executable_mb": 3,
        "hello_startup_ms": 100,
        "frame_800x600_ms": 0.1,
        "list_scroll_frame_ms": 0.2,
    },
    "metrics": {
        "hello_executable_bytes": os.path.getsize(hello_bin) if os.path.exists(hello_bin) else 0,
        "hello_startup_wall_ms": {
            "runs": startup_ms,
            "median_ms": startup_ms[len(startup_ms)//2] if startup_ms else None,
            "note": "combined: process start + first frame + PNG encode (see hello_startup_split)",
        },
        "hello_startup_split": {
            "process_start_ms": noop_ms[len(noop_ms)//2] if noop_ms else None,
            "noop_runs_ms": noop_ms,
            "setup_ms": (startup.get('setup_ns', 0) / 1e6) if startup else None,
            "first_frame_render_ms": (startup.get('first_frame_ns', 0) / 1e6) if startup else None,
            "png_encode_ms": (startup.get('png_encode_ns', 0) / 1e6) if startup else None,
            "startup_wall_ms": {
                "runs": startup_wall_ms,
                "median_ms": startup_wall_ms[len(startup_wall_ms)//2] if startup_wall_ms else None,
            },
            "process_exit_and_write_ms": (startup_wall_ms[len(startup_wall_ms)//2] - (startup.get('setup_ns', 0) / 1e6) - (startup.get('first_frame_ns', 0) / 1e6) - (startup.get('png_encode_ns', 0) / 1e6)) if startup and startup_wall_ms else None,
        },
        "hello_first_frame_render_ms": (startup.get('first_frame_ns', 0) / 1e6) if startup else None,
        "hello_peak_rss_kib": int(hello_peak_kib) if str(hello_peak_kib).isdigit() else None,
        "hello_peak_rss_elapsed": hello_elapsed,
        "idle_rss_800x600_kib": idle.get('vmrss_kib'),
        "hello_idle_rss_kib": hello_idle.get('vmrss_kib'),
        "hello_frame": {
            "frames": hello.get('frames'), "warmup": hello.get('warmup'),
            "median_ms": (hello.get('median_ns', 0) / 1e6) if hello else None,
            "mean_ms": (hello.get('mean_ns', 0) / 1e6) if hello else None,
            "min_ms": (hello.get('min_ns', 0) / 1e6) if hello else None,
        },
        "hello_static_frame": {
            "frames": hello_static.get('frames'), "warmup": hello_static.get('warmup'),
            "median_ms": (hello_static.get('median_ns', 0) / 1e6) if hello_static else None,
            "mean_ms": (hello_static.get('mean_ns', 0) / 1e6) if hello_static else None,
            "min_ms": (hello_static.get('min_ns', 0) / 1e6) if hello_static else None,
        },
        "list_scroll_frame": {
            "frames": lst.get('frames'), "warmup": lst.get('warmup'),
            "median_ms": (lst.get('median_ns', 0) / 1e6) if lst else None,
            "mean_ms": (lst.get('mean_ns', 0) / 1e6) if lst else None,
            "min_ms": (lst.get('min_ns', 0) / 1e6) if lst else None,
            "final_offset": lst.get('final_offset'),
            "avg_visible_rows": lst.get('avg_visible_rows'),
            "nodes": lst.get('nodes'),
        },
        "raster_micro": {
            "frames": ras.get('frames'), "warmup": ras.get('warmup'),
            "median_ms": (ras.get('median_ns', 0) / 1e6) if ras else None,
            "mean_ms": (ras.get('mean_ns', 0) / 1e6) if ras else None,
            "min_ms": (ras.get('min_ns', 0) / 1e6) if ras else None,
        },
        "parallel_comparison": {
            "hello_threads_1": {
                "parallel_workers": 1,
                "median_ms": (hello_t1.get('median_ns', 0) / 1e6) if hello_t1 else None,
                "mean_ms": (hello_t1.get('mean_ns', 0) / 1e6) if hello_t1 else None,
                "min_ms": (hello_t1.get('min_ns', 0) / 1e6) if hello_t1 else None,
            },
            "hello_threads_4": {
                "parallel_workers": hello_t4_workers.get('hello_parallel_workers'),
                "median_ms": (hello_t4.get('median_ns', 0) / 1e6) if hello_t4 else None,
                "mean_ms": (hello_t4.get('mean_ns', 0) / 1e6) if hello_t4 else None,
                "min_ms": (hello_t4.get('min_ns', 0) / 1e6) if hello_t4 else None,
            },
            "raster_threads_1": {
                "parallel_started": 0,
                "median_ms": (raster_t1.get('median_ns', 0) / 1e6) if raster_t1 else None,
                "mean_ms": (raster_t1.get('mean_ns', 0) / 1e6) if raster_t1 else None,
                "min_ms": (raster_t1.get('min_ns', 0) / 1e6) if raster_t1 else None,
            },
            "raster_threads_4": {
                "parallel_started": raster_t4_started.get('raster_parallel_started'),
                "median_ms": (raster_t4.get('median_ns', 0) / 1e6) if raster_t4 else None,
                "mean_ms": (raster_t4.get('mean_ns', 0) / 1e6) if raster_t4 else None,
                "min_ms": (raster_t4.get('min_ns', 0) / 1e6) if raster_t4 else None,
            },
        },
    },
}
results['verdicts'] = {
    "hello_executable_mb": verdict(results['metrics']['hello_executable_bytes'] / (1024*1024), 3, 'MB'),
    "hello_startup_ms": verdict(results['metrics']['hello_startup_wall_ms']['median_ms'], 100, 'ms'),
    "idle_rss_800x600_mb": verdict((results['metrics']['idle_rss_800x600_kib'] / 1024) if results['metrics']['idle_rss_800x600_kib'] else None, 28, 'MB'),
    "hello_frame_ms": verdict(results['metrics']['hello_frame']['median_ms'], 0.1, 'ms'),
    "list_scroll_frame_ms": verdict(results['metrics']['list_scroll_frame']['median_ms'], 0.2, 'ms'),
}

with open(output, 'w') as f:
    json.dump(results, f, indent=2, ensure_ascii=False)
    f.write('\n')
print(json.dumps(results['verdicts'], indent=2))
print(f'wrote {output}')
PY
