#!/usr/bin/env bash
# Run the full cpui-nax test suite: unit tests (tests/tests.n), integration
# tests (tests/integration/integration.n) and pixel snapshots
# (scripts/snapshot.sh, goldens under tests/snapshots/).
#
# usage: scripts/test.sh
#
# The pinned Nax compiler exits 0 even when assertions fail, so this wrapper
# inspects each runner's output for failure markers and a passing summary
# line, and returns a non-zero exit status itself if any suite fails.
# A final summary line reports the counts of each suite.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAILED_SUITES=()
PASSED_SUITES=()
DETAILS=()

# run_nax_suite NAME FILE -- run one `nax test` entry and record the result.
run_nax_suite() {
    local name="$1" file="$2"
    local log_file
    log_file="$(mktemp)"
    echo "== $name: $file =="
    "$ROOT/scripts/nax.sh" test "$file" 2>&1 | tee "$log_file"
    local nax_status=${PIPESTATUS[0]}
    local ok=1
    if [[ "$nax_status" -ne 0 ]]; then
        echo "error: nax test exited with status $nax_status" >&2
        ok=0
    fi
    if grep -Eq 'testing\.ASSERTION_FAILED|[0-9]+ failed\.' "$log_file"; then
        echo "error: $name reported failures" >&2
        ok=0
    fi
    local passed_line
    passed_line="$(grep -Eo 'All [0-9]+ tests passed\.' "$log_file" | head -1 || true)"
    if [[ -z "$passed_line" ]]; then
        echo "error: $name did not report a passing summary" >&2
        ok=0
    fi
    if [[ "$ok" -eq 1 ]]; then
        PASSED_SUITES+=("$name")
        DETAILS+=("$name: $passed_line")
    else
        FAILED_SUITES+=("$name")
        DETAILS+=("$name: FAILED")
    fi
    rm -f "$log_file"
}

run_nax_suite "unit" "tests/tests.n"
run_nax_suite "integration" "tests/integration/integration.n"

# Pixel snapshots: build each example, render one frame, compare pixel by
# pixel against the committed golden (exact tolerance by default).
echo "== snapshots: scripts/snapshot.sh =="
if "$ROOT/scripts/snapshot.sh"; then
    PASSED_SUITES+=("snapshots")
    DETAILS+=("snapshots: all goldens match (exact tolerance)")
else
    FAILED_SUITES+=("snapshots")
    DETAILS+=("snapshots: FAILED")
fi

echo
echo "test summary:"
for d in "${DETAILS[@]}"; do
    echo "  $d"
done
if [[ "${#FAILED_SUITES[@]}" -ne 0 ]]; then
    echo "FAILED suites: ${FAILED_SUITES[*]}" >&2
    exit 1
fi
echo "all suites passed (${#PASSED_SUITES[@]} suites: ${PASSED_SUITES[*]})"
exit 0
