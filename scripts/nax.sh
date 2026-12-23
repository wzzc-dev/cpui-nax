#!/usr/bin/env bash
# Wrapper around the pinned Nax compiler used by this repository.
#
# The verified local toolchain lives at
#   /home/chuang/Code/NaxUI/.toolchain/nax-src/build/nax
# Override with NAX (binary path) or NAX_ROOT (toolchain root containing build/nax).
#
# Before exec'ing nax, this wrapper prepares build/links/ from the system
# static libraries (libfreetype, libpng, libz, libbz2, libbrotli) and
# compiles the fortify shim (scripts/native/ft_shim.c) that statically
# linked FreeType needs under the Nax internal linker. package.toml
# [links] points at these files, so builds must go through this script.
#
# Graceful degradation: when the system static libraries (or a compiler)
# are unavailable, a stub archive with error-returning FT_* symbols is
# prepared instead. Builds and tests still succeed; core/font_ft.x
# reports FreeType unavailable and text falls back to the built-in
# bitmap font. Missing libraries are named with install hints on stderr.
set -uo pipefail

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

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LINKS_DIR="${ROOT}/build/links"
SHIM_SRC="${ROOT}/scripts/native/ft_shim.c"
STUB_SRC="${ROOT}/scripts/native/ft_stub.c"

prepare_links() {
    # Fast path: everything already prepared and up to date.
    if [[ -f "${LINKS_DIR}/ft_shim.o" && -f "${LINKS_DIR}/libfreetype.a" \
       && -f "${LINKS_DIR}/libpng16.a" && -f "${LINKS_DIR}/libz.a" \
       && -f "${LINKS_DIR}/libbz2.a" && -f "${LINKS_DIR}/libbrotlidec.a" \
       && -f "${LINKS_DIR}/libbrotlicommon.a" ]]; then
        return 0
    fi
    mkdir -p "${LINKS_DIR}"

    # Locate a static library (system multiarch dir first, then search).
    find_lib() {
        local base="$1"
        for dir in /usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib /usr/local/lib; do
            if [[ -f "${dir}/${base}.a" ]]; then
                echo "${dir}/${base}.a"
                return 0
            fi
        done
        local found
        found="$(find /usr/lib /usr/local/lib -name "${base}.a" 2>/dev/null | head -1)"
        if [[ -n "${found}" ]]; then
            echo "${found}"
            return 0
        fi
        return 1
    }

    local need_stub=0
    if ! find_lib libfreetype >/dev/null; then
        need_stub=1
        echo "warning: libfreetype.a not found; FreeType will be unavailable (bitmap font fallback)." >&2
        echo "  install it with: apt-get install libfreetype-dev  (Debian/Ubuntu)" >&2
    fi

    # Copy the real static libraries when available; skip silently when
    # the FreeType stub is in use (nothing references them then).
    local lib src
    for lib in libfreetype libpng16 libz libbz2 libbrotlidec libbrotlicommon; do
        if src="$(find_lib "${lib}")"; then
            cp -f "${src}" "${LINKS_DIR}/${lib}.a"
        elif [[ "${need_stub}" -eq 0 ]]; then
            echo "warning: ${lib}.a not found; linking may fail if its symbols are needed." >&2
            echo "  install it with: apt-get install libfreetype-dev libpng-dev zlib1g-dev libbz2-dev libbrotli-dev" >&2
        fi
    done

    if command -v gcc >/dev/null 2>&1; then
        # Fortify shim (only needed with the real FreeType).
        if [[ "${need_stub}" -eq 0 ]]; then
            if [[ ! -f "${LINKS_DIR}/ft_shim.o" || "${SHIM_SRC}" -nt "${LINKS_DIR}/ft_shim.o" ]]; then
                gcc -c -O2 -fno-stack-protector "${SHIM_SRC}" -o "${LINKS_DIR}/ft_shim.o" 2>/dev/null \
                    || echo "warning: compiling ft_shim.c failed; FreeType linking may fail." >&2
            fi
        fi
        if [[ "${need_stub}" -eq 1 && ! -f "${LINKS_DIR}/libfreetype.a" ]]; then
            gcc -c -O2 "${STUB_SRC}" -o "${LINKS_DIR}/ft_stub.o" 2>/dev/null \
                && ar rcs "${LINKS_DIR}/libfreetype.a" "${LINKS_DIR}/ft_stub.o" \
                && rm -f "${LINKS_DIR}/ft_stub.o" \
                || echo "warning: building FreeType stub archive failed; see package.toml [links]." >&2
            # Empty archives for the other [links] entries (unreferenced
            # while FreeType is stubbed).
            for lib in libpng16 libz libbz2 libbrotlidec libbrotlicommon; do
                if [[ ! -f "${LINKS_DIR}/${lib}.a" ]]; then
                    ar rcs "${LINKS_DIR}/${lib}.a" 2>/dev/null || true
                fi
            done
        fi
    else
        echo "warning: gcc not found; cannot prepare FreeType static linking (bitmap font fallback)." >&2
    fi
}

prepare_links
exec "${NAX_BIN}" "$@"
