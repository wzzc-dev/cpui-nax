# Glyph-cache residual — chain-walk and hash cost

Base: `main` tip `20e3c7b` (PR #23 merged). PR #18 replaced the
4,096-slot linear scan with a 1,024-bucket hash index over the
unchanged FIFO ring. This item probes what remains — chain walk vs
hash computation — and then tries a direct-index / open-addressing
table over the same ring, same key (`face_id`, `pixel_size` as
passed, `code`, plus `valid`), same FIFO eviction semantics
(`ft_cache_store` overwrites slot `ft_cache_next`, advances modulo
4,096).

## Probe (step 1, checkpoint)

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
remaining per-lookup cost is (a) the hash mix itself (three `u32`
multiplies plus two xor-shift/multiply finaliser rounds) and (b) a
single field comparison on an entry that is ~8 KB apart from its
neighbours (`ft_cache_entry_t` embeds an 8 KB `ft_glyph_t`), i.e.
one strided cache-line touch per lookup. An open-addressing table
of compact 16-byte entries (`face_id`, `pixel_size`, `code`,
`slot_idx`) keeps the ring and FIFO eviction untouched, removes
both the chain walk and the 8 KB stride, and keeps the same hash
quality — that is the candidate implemented in step 2. A cheaper
hash alone can only save a few ns per lookup (the mix is already
~5 multiplies), so it is only tried as iteration 2 if the table
alone is not a clean win.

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
