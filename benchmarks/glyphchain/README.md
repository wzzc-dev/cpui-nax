# Glyph-cache residual — chain-walk and hash cost

Base: `main` tip `20e3c7b` (PR #23 merged). PR #18 replaced the
4,096-slot linear scan with a 1,024-bucket hash index over the
unchanged FIFO ring. This item probed what remains — chain walk vs
hash computation — and tried a direct-index / open-addressing table
over the same ring, same key (`face_id`, `pixel_size` as passed,
`code`, plus `valid`), same FIFO eviction semantics
(`ft_cache_store` overwrites slot `ft_cache_next`, advances modulo
4,096).

**Verdict: no-go.** Two implementation iterations were tried and
both made the unprofiled medians worse. All code changes were
reverted; only the env-gated probe (`CPUI_GLYPH_PROBE=1`,
default off) and this document remain.

## Probe (step 1, checkpoint `cbba234`)

Env-gated `CPUI_GLYPH_PROBE=1` in `core/prof.x` / `core/font_ft.x`
(independent of `CPUI_PAINT_PROFILE`, default off). The probe path
walks the *whole* bucket chain so chain length is exact, and times
the hash computation and the chain walk separately. Timers include
two `clock_gettime` calls each, so absolute ns are inflated — the
counts (chain lengths, depths, miss steps) are exact. Reported by
`benchmarks/bench/bench.n` `report_glyph_probe` after the measured
frames only (warmup excluded by `prof_reset`).

Measured frames only: hello 200 frames, list 120 frames.

### hello (200 frames, warmup 20)

| metric | value |
|---|---|
| lookups | 359,800 (1,799.0 / frame) |
| hits / misses | 359,800 / 0 (matches `CPUI_PAINT_PROFILE=1` `ft_cache_hits`/`ft_cache_misses`) |
| chain length 1 | 359,800 (100.0%) |
| chain length 2+ | 0 |
| hit depth 0 (head) | 359,800 (100.0%) |
| mean chain length | 1.000 |
| mean hit depth | 0.000 |
| hash (probe, inflated) | 38.93 ns / lookup |
| walk (probe, inflated) | 48.55 ns / lookup |

### list (120 frames, warmup 20)

| metric | value |
|---|---|
| lookups | 508,581 (4,238.2 / frame) |
| hits / misses | 508,573 / 8 (matches profiled counts) |
| chain length 1 | 455,017 (89.5% of lookups) |
| chain length 2 | 53,556 (10.5%) |
| chain length 3+ | 0 |
| hit depth 0 | 455,017 |
| hit depth 1 | 53,556 |
| mean chain length | 1.105 |
| mean hit depth | 0.105 |
| miss steps (entries compared on the 8 misses) | 0 (all misses land in empty buckets) |
| hash (probe, inflated) | 37.37 ns / lookup |
| walk (probe, inflated) | 49.05 ns / lookup |

### What the probe says

There is no chain-walk problem left to fix: the longest chain ever
seen is 2, and 100% of hello lookups hit the bucket head. The
remaining per-lookup cost is (a) the hash mix itself and (b) a
single field comparison on an entry that is ~8 KB apart from its
neighbours (`ft_cache_entry_t` embeds an 8 KB `ft_glyph_t`). An
open-addressing table of compact 16-byte entries (`face_id`,
`pixel_size`, `code`, `slot_idx`) was the candidate: it keeps the
ring and FIFO eviction untouched, removes both the chain walk and
the 8 KB stride, and keeps the same hash quality.

## Iteration 1 — open-addressing table

`core/font_ft.x` only: 8,192-entry compact table (load factor
≤ 0.5), linear probing, backward-shift deletion on FIFO eviction
(Knuth 6.4R), `ft_cache_find` via probe, `ft_cache_store` removing
the overwritten slot's old key before inserting the new one. Same
hash mix as #18. Correctness: profiled counts unchanged (hello
359,800 hits / 0 misses / `ft_render_ns=0`; list 508,573 / 8),
unit 14/14 passed.

Unprofiled, interleaved A/B, 3 pairs, before = base `20e3c7b`,
after = iteration 1 (per-pair medians; raw runs in the A/B script
output, not committed):

| metric | before median | after median | delta |
|---|---:|---:|---:|
| hello_full | 2.816 ms | 3.130 ms | **+11.2%** |
| hello_static | 0.404 ms | 0.315 ms | −22.0% |
| list_scroll | 5.378 ms | 5.711 ms | **+6.2%** |
| list_static | 5.350 ms | 5.537 ms | +3.5% |

Profiled `ft_lookup_ns` barely moved (hello 21.2 → 21.8 ms,
list 31.1 → 32.4 ms per run), so the table did not even buy the
lookup time it was supposed to. `hello_static` improved because
measurement is pure `ft_glyph_advance`, but the headline full-frame
numbers got worse in every pair.

## Iteration 2 — inlined probe + cheaper hash

Dropped the `ft_index_probe` helper call and the `ft_cache()`
indirection from the hot path, and cut the hash to one xor-shift
finaliser (the probe showed chain lengths of at most 2, so the
second multiply/shift bought nothing). Profiled `ft_lookup_ns`
did fall (hello 19.7 ms, list 28.1 ms), but unprofiled medians
still got worse:

| metric | before median | after median | delta |
|---|---:|---:|---:|
| hello_full | 2.730 ms | 3.010 ms | **+10.3%** |
| hello_static | 0.301 ms | 0.354 ms | +17.6% |
| list_scroll | 5.036 ms | 5.517 ms | **+9.6%** |
| list_static | 5.166 ms | 5.518 ms | +6.8% |

## Why the table lost

The bucket-head chain is already a direct index for the common
case: one hash, one head load, one field comparison, done. The
open-addressing table replaced that with a hash plus a probe loop
with a data-dependent exit — under the pinned Nax codegen the
loop and the extra indirection cost more than the 8 KB stride it
removed, and the probe timers (which included two clock calls)
overstated how much of the lookup the stride actually was. The
`ft_lookup_ns` profiled win in iteration 2 did not survive to
unprofiled frame times, which is the only number that matters
here. Per the task's timebox (two iterations, then stop), no
further tuning was attempted.

## Before medians (unprofiled, base `20e3c7b`, 3 runs)

`benchmarks/bench/bench.n`, `hello --frames 200 --warmup 20`,
`list --frames 120 --warmup 20`. Raw output in `raw/`.

| metric | run 1 | run 2 | run 3 | median |
|---|---:|---:|---:|---:|
| hello_full | 2.857 ms | 2.717 ms | 2.774 ms | **2.774 ms** |
| hello_static | 0.316 ms | 0.299 ms | 0.346 ms | **0.316 ms** |
| list_scroll | 5.042 ms | 5.104 ms | 4.919 ms | **5.042 ms** |
| list_static | 5.048 ms | 5.200 ms | 4.975 ms | **5.048 ms** |

Note: `hello_static` / `list_static` still build and measure the UI
(`ft_glyph_advance` runs in layout), so they are not neutral
controls for a cache change — they move with the lookup too, as in
`benchmarks/glyphcache/README.md`.

## Verification (reverted state, base `20e3c7b` + probe only)

- Unit: `timeout 180 ./scripts/nax.sh test tests/tests.n` —
  **All 14 passed**.
- Integration: `timeout 240 ./scripts/nax.sh test
  tests/integration/integration.n` — **All 28 passed**.
- Snapshots: `timeout 540 ./scripts/snapshot.sh` — **6 passed, 0
  failed**, 0 differing pixels, max channel delta 0 on every golden.
- `CPUI_PAINT_PROFILE=1`: hello 359,800 hits / 0 misses,
  `ft_render_ns=0`; list 508,573 hits / 8 misses — identical to
  before (the probe is independent of this switch and off by
  default).

Edge cases: unchanged by construction — the production lookup,
store, ring cursor, and negative-caching paths are byte-for-byte
the base implementation; only the env-gated probe path was added
to `ft_cache_find`. The ring-wrap (4,097 distinct keys evicting
the first), negative-cache (space / unmapped codepoints), and
cross-face / cross-size behaviour documented in
`benchmarks/glyphcache/README.md` therefore still hold.
