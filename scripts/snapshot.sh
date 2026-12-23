#!/usr/bin/env bash
# Pixel-snapshot harness for cpui-nax.
#
# Builds each representative example once, renders one deterministic frame
# offscreen, and compares the PNG pixel-by-pixel against the golden under
# tests/snapshots/. The software renderer is deterministic: the same build
# rendered twice produces byte-identical PNGs, so the default tolerance is
# EXACT (0 differing pixels, max channel delta 0). No example source is
# changed; only the existing --png/--json/--theme/--width/--height flags are
# used (theme uses --appearance for the theme example, which has no
# --theme flag; list fixes its own 900x640 viewport).
#
# Snapshots covered (example, theme, width x height):
#   hello    light   800x600    (flag --theme)
#   gallery  light   900x1400   (flag --theme)
#   catalog  light   900x760    (no theme flag; ctx is light by default)
#   list     light   900x640    (flag --theme; size fixed by the example)
#   canvas   light   800x640    (flag --theme)
#   theme    dark    900x600    (flag --appearance dark)
#
# usage:
#   scripts/snapshot.sh            compare against goldens (default)
#   scripts/snapshot.sh --update   regenerate goldens from current builds
#                                  (run only after visually verifying the
#                                  frames are not blank: the harness prints
#                                  the example's own frame/node report and
#                                  rejects frames with 0 nodes)
#   scripts/snapshot.sh --max-diff N
#                                  allow up to N differing pixels (default 0)
#
# Build artifacts and current renders go to out/snapshots/ (gitignored).
# Goldens live in tests/snapshots/<name>.png and are committed.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GOLDEN_DIR="$ROOT/tests/snapshots"
OUT_DIR="$ROOT/out/snapshots"
UPDATE=0
MAX_DIFF=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --update) UPDATE=1; shift ;;
        --max-diff) MAX_DIFF="${2:?--max-diff needs a value}"; shift 2 ;;
        *) echo "error: unknown argument: $1" >&2; exit 2 ;;
    esac
done

mkdir -p "$GOLDEN_DIR" "$OUT_DIR"

# name|source|extra args|expected width|expected height|minimum nodes
SNAPSHOTS=(
    "hello|examples/hello/hello.n|--theme light|800|600|5"
    "gallery|examples/gallery/gallery.n|--theme light|900|1400|20"
    "catalog|examples/catalog/catalog.n||900|760|20"
    "list|examples/list/list.n|--theme light|900|640|20"
    "canvas|examples/canvas/canvas.n|--theme light|800|640|10"
    "theme|examples/theme/theme.n|--appearance dark|900|600|20"
)

failures=0
passed=0
for entry in "${SNAPSHOTS[@]}"; do
    IFS='|' read -r name source extra_args exp_w exp_h min_nodes <<< "$entry"
    actual_png="$OUT_DIR/$name.png"
    actual_json="$OUT_DIR/$name.json"
    bin="$OUT_DIR/$name.bin"
    golden="$GOLDEN_DIR/$name.png"

    echo "snapshot: $name ($source ${extra_args:-default theme})"
    if ! "$ROOT/scripts/nax.sh" build "$source" -o "$bin" >"$OUT_DIR/$name.build.log" 2>&1; then
        echo "  FAIL: build failed; see $OUT_DIR/$name.build.log" >&2
        cat "$OUT_DIR/$name.build.log" >&2
        failures=$((failures + 1))
        continue
    fi
    # shellcheck disable=SC2086
    run_out="$("$bin" --png "$actual_png" --json "$actual_json" $extra_args --width "$exp_w" --height "$exp_h" 2>&1)"
    run_status=$?
    echo "$run_out" | sed 's/^/  /'
    if [[ $run_status -ne 0 ]]; then
        echo "  FAIL: example exited with status $run_status" >&2
        failures=$((failures + 1))
        continue
    fi
    if ! grep -Eq "png .* -> ok" <<< "$run_out"; then
        echo "  FAIL: example did not report a successful PNG write" >&2
        failures=$((failures + 1))
        continue
    fi

    # Reject blank/empty frames as goldens: the example must report a
    # non-trivial node count and the frame must match the requested size.
    node_count="$(grep -Eo 'nodes=[0-9]+' <<< "$run_out" | head -1 | grep -Eo '[0-9]+' || true)"
    if [[ -z "$node_count" || "$node_count" -lt "$min_nodes" ]]; then
        echo "  FAIL: suspicious frame: nodes=${node_count:-unknown} (expected >= $min_nodes)" >&2
        failures=$((failures + 1))
        continue
    fi
    if [[ "$UPDATE" -eq 1 ]]; then
        cp "$actual_png" "$golden"
        echo "  golden updated: $golden (nodes=$node_count, ${exp_w}x${exp_h})"
        passed=$((passed + 1))
        continue
    fi
    if [[ ! -f "$golden" ]]; then
        echo "  FAIL: missing golden $golden (run scripts/snapshot.sh --update)" >&2
        failures=$((failures + 1))
        continue
    fi
    # NOTE: do not pipe png_diff through sed here: without `set -o pipefail`
    # the `if` would see sed's exit status (always 0) and every mismatch
    # would be counted as a pass.
    if python3 -I "$ROOT/scripts/png_diff.py" "$golden" "$actual_png" --max-diff "$MAX_DIFF"; then
        passed=$((passed + 1))
    else
        echo "  FAIL: pixel mismatch against $golden" >&2
        failures=$((failures + 1))
    fi
done

echo "snapshot summary: $passed passed, $failures failed (tolerance: max $MAX_DIFF differing pixels)"
if [[ "$failures" -ne 0 ]]; then
    exit 1
fi
exit 0
