#!/usr/bin/env bash
# Run the embedded Nax test suite for cpui-nax.
#
# usage: scripts/test.sh [test-entry.n]   (default: tests/tests.n)
#
# The pinned Nax compiler exits 0 even when assertions fail, so this wrapper
# inspects the runner output for failure markers and a passing summary line and
# returns a non-zero exit status itself.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_FILE="${1:-tests/tests.n}"
cd "$ROOT"

LOG_FILE="$(mktemp)"
trap 'rm -f "$LOG_FILE"' EXIT

"$ROOT/scripts/nax.sh" test "$TEST_FILE" 2>&1 | tee "$LOG_FILE"
NAX_STATUS=${PIPESTATUS[0]}

if [[ "$NAX_STATUS" -ne 0 ]]; then
    echo "error: nax test exited with status $NAX_STATUS" >&2
    exit "$NAX_STATUS"
fi

if grep -Eq 'testing\.ASSERTION_FAILED|[0-9]+ failed\.|FAILED' "$LOG_FILE"; then
    echo "error: embedded tests reported failures" >&2
    exit 1
fi

if ! grep -Eq 'All [0-9]+ tests passed\.' "$LOG_FILE"; then
    echo "error: test runner did not report a passing summary" >&2
    exit 1
fi

exit 0
