#!/usr/bin/env bash
# Build the Nax and C code-generation kernels and run each 5 times,
# printing median ns per kernel. Usage: benchmarks/codegen/run.sh [outdir]
# Writes raw outputs to $OUTDIR/{nax,c_o2,c_o3}/<kernel>.log and a
# summary table to stdout. Reproducibility: see report.md for the exact
# command lines and environment.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# Default to a temp dir so rerunning without an argument does not leave
# built binaries inside the repo tree.
OUT="${1:-$(mktemp -d /tmp/codegen-runs.XXXXXX)}"
echo "output dir: $OUT"
mkdir -p "$OUT/nax" "$OUT/c_o2" "$OUT/c_o3" "$OUT/nax_v3"

echo "== nax (default cpu) =="
"$ROOT/scripts/nax.sh" build -o "$OUT/codegen_nax" "$ROOT/benchmarks/codegen/codegen.n" || exit 1
echo "== nax --cpu x86-64-v3 =="
"$ROOT/scripts/nax.sh" build --cpu x86-64-v3 -o "$OUT/codegen_nax_v3" "$ROOT/benchmarks/codegen/codegen.n" || exit 1
echo "== gcc -O2 =="
gcc -O2 -Wall -Wextra -o "$OUT/kernels_o2" "$ROOT/benchmarks/codegen/kernels.c" || exit 1
echo "== gcc -O3 =="
gcc -O3 -Wall -Wextra -o "$OUT/kernels_o3" "$ROOT/benchmarks/codegen/kernels.c" || exit 1

for k in intloop fill blend textscan call; do
    "$OUT/codegen_nax" "$k" > "$OUT/nax/$k.log" 2>&1
    "$OUT/codegen_nax_v3" "$k" > "$OUT/nax_v3/$k.log" 2>&1
    "$OUT/kernels_o2" "$k" > "$OUT/c_o2/$k.log" 2>&1
    "$OUT/kernels_o3" "$k" > "$OUT/c_o3/$k.log" 2>&1
done

python3 - "$OUT" <<'PY'
import re, statistics, sys, os
out = sys.argv[1]
def med(path):
    vals = []
    for line in open(path):
        m = re.match(r'kernel=\w+ run=\d+ ns=(\d+)', line)
        if m: vals.append(int(m.group(1)))
    assert len(vals) == 5, (path, vals)
    return statistics.median(vals)
for k in ['intloop', 'fill', 'blend', 'textscan', 'call']:
    n = med(f'{out}/nax/{k}.log'); v3 = med(f'{out}/nax_v3/{k}.log')
    o2 = med(f'{out}/c_o2/{k}.log'); o3 = med(f'{out}/c_o3/{k}.log')
    print(f'{k:9s} nax={n:>12d}  nax_v3={v3:>12d}  c_O2={o2:>12d}  c_O3={o3:>12d}  '
          f'nax/c_O2={n/o2:.2f}x  nax_v3/c_O2={v3/o2:.2f}x')
PY
