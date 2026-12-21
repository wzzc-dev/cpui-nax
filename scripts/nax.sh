#!/usr/bin/env bash
# Wrapper around the pinned Nax compiler used by this repository.
#
# The verified local toolchain lives at
#   /home/chuang/Code/NaxUI/.toolchain/nax-src/build/nax
# Override with NAX (binary path) or NAX_ROOT (toolchain root containing build/nax).
set -euo pipefail

DEFAULT_ROOT="/home/chuang/Code/NaxUI/.toolchain/nax-src"
if [[ -z "${NAX_ROOT:-}" ]]; then
    if [[ -x "${DEFAULT_ROOT}/build/nax" ]]; then
        NAX_ROOT="${DEFAULT_ROOT}"
    elif [[ -n "${NAX:-}" ]]; then
        NAX_ROOT="$(cd "$(dirname "${NAX}")/.." 2>/dev/null && pwd || true)"
    else
        echo "error: nax compiler not found. Set NAX to the nax binary or NAX_ROOT to the toolchain root." >&2
        exit 2
    fi
fi
NAX_BIN="${NAX:-${NAX_ROOT}/build/nax}"
if [[ ! -x "${NAX_BIN}" ]]; then
    echo "error: nax binary is not executable: ${NAX_BIN}" >&2
    exit 2
fi
export NAX_ROOT
exec "${NAX_BIN}" "$@"
