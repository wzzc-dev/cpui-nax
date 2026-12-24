# Glyph-cache hash index — replacing the `ft_cache_find` linear scan

Base: `main` at `f61d0c6` (PR #17 merged). Change: `core/font_ft.x` only.

## What was slow

`ft_cache_find` scanned all 4,096 slots of the glyph cache on every
lookup, comparing scalar fields in place. The cache itself was already
100% hit after warmup (`ft_render_ns` ~ 0 in profiled runs), but the
scan cost `text_lookup` 0.13 ms (hello) / 0.61 ms (list) and
`text_measure` 0.25 ms / 0.80 ms per frame (see
`benchmarks/paint-decomp/report.md`, rank 3).

## Key fields (verified in the code)

`ft_cache_find` compared exactly three fields, plus `valid`:

- `face_id` (0..7, `FT_FACE_*`)
- `pixel_size` (as passed by the caller — **unclamped**; `ft_render`
  clamps `< 1` to 1 internally, but lookup/store both key on the raw
  argument, so that behaviour is preserved)
- `code` (codepoint)

No style flags exist separately: bold/italic/mono/CJK are encoded in
`face_id`. There is no LRU or generational eviction — `ft_cache_store`
is a FIFO ring that overwrites slot `ft_cache_next` and advances the
cursor modulo 4,096. That eviction behaviour is preserved exactly.

## Index scheme

A side hash index over the unchanged ring:

- 1,024 bucket heads (`int[FT_INDEX_BUCKETS]`) plus a per-slot `next`
  pointer (`int[FT_CACHE_CAP]`), both plain sized arrays initialised to
  -1 once on first use in `ft_cache()`.
- `ft_cache_bucket(face_id, code, pixel_size)`: a `u32` multiplicative
  mix (2654435761 / 2246822519 / 3266489917) with two xor-shift/finaliser
  rounds; the top 10 bits select the bucket. Wrapping `u32` arithmetic
  makes negative `pixel_size`/`code` inputs safe.
- `ft_cache_find` walks only the selected bucket's chain and still
  compares `valid`, `face_id`, `pixel_size`, and `code` in place.
- `ft_cache_store` unlinks the overwritten slot from its old bucket
  chain first, then pushes it onto the new key's chain. So an evicted
  key misses exactly as it would have under the linear scan.

### Why a hit can never return a different glyph

The hash is only a bucket selector; membership is decided by the same
three-field comparison the linear scan used. The chain contains exactly
the valid slots stored under that hash, so a chain hit is the same slot
the scan would have found (duplicates cannot occur: the store path only
runs on a miss, and a re-store of an identical key would produce the
same glyph/advance anyway). Bucket collisions only cost an extra field
comparison, never a wrong return.

## Compiler quirks worked around

Two pinned-toolchain issues, both in `core/font_ft.x`:

- Subscript assignment through the raw `ft_cache_ptr` global
  (`ft_cache_ptr[slot] = ...`) trips an assertion in
  `linear_array_access`; writes go through the `ft_cache()` local.
- A condition-only `for` loop that exits via `break` drops the chain
  advance, so a mid-chain hit re-tested the same entry forever. The
  loop is guarded by `found < 0` instead.

## Edge cases checked

- Same key repeatedly: identical advance every time (hit path).
- Space (negative-cached miss, `present=false`, `advance=0`): returns
  0.0 on repeat lookups without re-rendering.
- Different `face_id` / `pixel_size` for the same codepoint: distinct
  advances, no cross-hit.
- Ring wrap: storing 4,097 distinct keys (codes 65..4161, face 0,
  size 16) evicts the first key. Victim code 65 ('A', advance 11)
  returns the same advance on re-query after the wrap — it was
  evicted and re-rendered, not served from a stale chain entry — and
  survivor code 122 ('z', advance 8, stored during the fill and still
  within the last 4,096 slots) returns the same advance on repeat
  queries. The fill also exercises negative caching: 1,444 of the
  4,096 fill keys had a real advance; the rest are unmapped
  codepoints cached at 0.0.
- `CPUI_PAINT_PROFILE=1` (after): hello 359,800 hits / 0 misses /
  `ft_render_ns=0`; list 508,573 hits / 8 misses (identical counts to
  before). Unchanged behaviour, faster lookup.

## Benchmarks (unprofiled, interleaved A/B)

`benchmarks/bench/bench.n`, 5 pairs, alternating before/after,
`hello --frames 200 --warmup 20` and `list --frames 120 --warmup 20`,
medians of the 5 per-run medians. Before = `f61d0c6`, after = this
branch. Both binaries built with `./scripts/build.sh`.

| metric        | before median | after median | delta    |
|---------------|--------------:|-------------:|---------:|
| hello_full    | 3.530 ms      | 3.167 ms     | −10.3%  |
| hello_static  | 0.453 ms      | 0.330 ms     | −27.0%  |
| list_scroll   | 6.480 ms      | 5.565 ms     | −14.1%  |
| list_static   | 6.603 ms      | 5.607 ms     | −15.1%  |

Per-run medians (ms):

| metric        | before runs                          | after runs                           |
|---------------|--------------------------------------|--------------------------------------|
| hello_full    | 3.578, 3.530, 3.316, 3.323, 3.536   | 3.167, 3.285, 3.136, 3.408, 2.987    |
| hello_static  | 0.471, 0.443, 0.428, 0.489, 0.453   | 0.292, 0.373, 0.317, 0.393, 0.330    |
| list_scroll   | 6.480, 6.633, 6.331, 6.563, 6.143   | 5.926, 5.430, 5.565, 5.758, 5.392    |
| list_static   | 6.603, 6.864, 5.836, 6.643, 6.361   | 5.607, 5.588, 5.824, 5.681, 5.402    |

Notes on interpretation: `hello_static` / `list_static` still build
and measure the UI (they skip only painting), so they are **not**
neutral controls for a cache change — both move because text
measurement (`ft_glyph_advance`) goes through the index. The headline
numbers are `hello_full` and `list_scroll`. `hello`'s run-to-run
spread overlaps somewhat (before 3.32–3.58, after 2.99–3.41), so the
hello gain is modest; the list gain is consistent in every pair.
Profiled `ft_lookup_ns` drops from 62.3 ms (hello) / 133.8 ms (list)
to 21.5 ms / 31.2 ms per 200/120-frame run, and `text_measure_ns`
from 89.6 ms / 143.5 ms to 50.4 ms / 67.0 ms — the scan was the
dominant term, as predicted.

## Verification

- Unit: `timeout 180 ./scripts/nax.sh test tests/tests.n` — **All 14 passed**.
- Integration: `timeout 240 ./scripts/nax.sh test tests/integration/integration.n` — **All 28 passed**.
- Snapshots: `timeout 540 ./scripts/snapshot.sh` — **6 passed, 0 failed**,
  0 differing pixels, max channel delta 0 on every golden.
