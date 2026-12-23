#!/usr/bin/env bash
# Build a Nax entry file from inside this package.
# usage: scripts/build.sh <source.n> [output]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="${1:?source .n file required}"
OUTPUT="${2:-}"
cd "$ROOT"
if [[ -n "$OUTPUT" ]]; then
    exec "$ROOT/scripts/nax.sh" build "$SOURCE" -o "$OUTPUT"
fi
exec "$ROOT/scripts/nax.sh" build "$SOURCE"
