# text_ft ink-loop batching — probe, inline blend, and why run-length is a no-go

Base: `main` at `a525207` (PR #22 merged). Scope: `core/frame.n`
(`frame_t.text_ft` ink loop + `ink_blend_inline`), `core/prof.x`
(CPUI_INK_PROBE), `benchmarks/bench/bench.n` (probe report).
Glyph-cache lookup (`core/font_ft.x`), stroke/SDF, damage,
parallel dispatch, and PNG encode are untouched.

## 1. Probe first: is there run-length structure?

`CPUI_INK_PROBE=1` (env-gated, default off, in `core/prof.x` +
`core/frame.n`) duplicates the ink loop's clip checks and
`blend_at` calls while additionally grouping consecutive
in-clip, nonzero cells with the same coverage byte into runs
(runs break at cov == 0, a coverage change, an x-clip cut, and
row ends). Pixels are unchanged by the probe. Per frame:

| Scene | glyphs | in-clip cells | nonzero | cov == 255 | partial | cov == 0 | x-clipped | runs |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| hello (200 frames) | 145.0 | 9704.0 | 6244.0 | 733.0 (11.7%) | 5511.0 (88.3%) | 3460.0 | 0.0 | 5870.0 |
| list (120 frames) | 640.4 | 7894.2 | 5155.9 | 468.0 (9.1%) | 4687.8 (90.9%) | 2738.3 | 53.5 | 4901.0 |

Run-length distribution (per scene, total over the run):

| len | hello | list |
|---:|---:|---:|
| 1 | 1,135,200 | 575,743 |
| 2 | 21,800 | 5,646 |
| 3 | 11,000 | 886 |
| 4 | 2,400 | 2,346 |
| 5 | 600 | 1,652 |
| 6 | 600 | 1,540 |
| 7 | 400 | 304 |
| 8 | 1,200 | 0 |
| 9+ | 800 | 0 |
| max | 11 | 7 |

**96.7% of hello runs and 97.9% of list runs have length 1.**
Run-length batching can save at most (nonzero − runs) =
**374 blend calls/frame (hello) / 255 (list)** — 6.0% / 4.9% of
ink pixels — before paying any batching bookkeeping. The
FreeType coverage ramp changes byte-to-byte almost everywhere,
so same-coverage runs essentially do not exist. **Run-length
batching is a no-go, measured.** The remaining cost is the
per-pixel `blend_at` dispatch itself (init guard, profiler
hooks, float coverage conversion, re-reading the colour
fields), so iteration 1 attacks the dispatch instead of runs.

## 2. Iteration 1: inline the blend when profiling is off

`ink_blend_inline` (core/frame.n) reproduces `blend_at`'s exact
lookup math with `cov_i` replaced by the coverage byte `b`.
Equivalence rests on an exhaustive check over all 256 byte
values: `(b as f32 / 255.0) -> clamp(0, 1) -> * 255.0 + 0.5`
recovers `b` exactly (0 mismatches). The cov_a == 255
direct-write identity, the `colour.a != 255` path, the channel
clamps, and the `cov_a <= 0` early-out are all kept. The caller
already enforces the clip (`cx0 <= px < cx1`, `cy0 <= py < cy1`,
both inside the canvas) and skips cov == 0 cells, so no
out-of-canvas write can occur and negative/zero-coverage
pixels behave exactly as before. The profiled path still calls
`blend_at`, so `blend_calls` / `edge_calls` / `opaque_calls`
are unchanged (verified: hello 3,756,600 / 1,772,600 /
1,984,000 and list 2,634,575 / 1,191,010 / 1,443,565 before
and after, identical).

## 3. Iteration 2: lift source constants out of the pixel loop

`ink_blend_inline` takes the source channel bytes and the
packed colour as parameters, computed once per glyph instead
of re-reading the `color` fields on every ink pixel. Pure
loop-invariant hoist; arithmetic unchanged.

Two iterations, per the cap. Iteration 2 was neutral to
slightly positive (hello −3.1% vs iteration 1 over 3 pairs,
list −0.7%), so no further tuning.

## 4. Before / after (unprofiled)

Host: Intel Xeon Gold 5218 @ 2.30 GHz, 32 vCPU, KVM, Nax
v0.7.4 via `scripts/nax.sh`. Two binaries built from `a525207`
(before) and from this branch (after, iteration 2). Six
interleaved A/B pairs (before, after, …) per batch, two
batches = 12 pairs per scene; medians pooled over all 12
runs per side. Raw logs in `benchmarks/textblend/raw/`
(`*-before-*` / `*-after-*` = batch 1, `*-final-before-*` /
`*-final-after-*` = batch 2, plus `*-it1-*` / `*-it2-*` for
the iteration-1 vs iteration-2 comparison).

| Scene | Before median | After median | Delta |
|---|---:|---:|---:|
| hello (`hello --frames 200 --warmup 20`) | 3.224 ms | 3.083 ms | **−4.4%** |
| list (`list --frames 120 --warmup 20`) | 5.669 ms | 5.634 ms | **−0.6%** |
| hello_static (paint skipped, control) | 0.332 ms | 0.352 ms | +6.0% (noise) |
| list_static | 5.790 ms | 5.674 ms | −2.0% |

Final batch (6 pairs, iteration 2 only): hello 3.317 →
3.088 ms (−6.9%, after wins 4/6); list 5.645 → 5.590 ms
(−1.0%, after wins 5/6). The list gain is small because ink
is only 5,156 px/frame there and stroke_rounded dominates
(list paint ~5.5 ms vs hello ~3.2 ms). hello_static, whose
path is unchanged by this work, moved +6% between batches —
the same order as the list delta — so the list number is
reported as a consistent-but-small win, not a precise claim.
The hello win is the reliable signal: it held in both
batches and in the iteration-1-only batch (5/6 wins).

## 5. Verification

- Unit: `timeout 180 ./scripts/nax.sh test tests/tests.n` →
  **All 14 passed.**
- Integration: `timeout 240 ./scripts/nax.sh test
  tests/integration/integration.n` → **All 28 passed.**
- Snapshots: `timeout 540 ./scripts/snapshot.sh` → **6 passed,
  0 failed**, 0 differing pixels and max channel delta 0 on
  every golden (hello, gallery, catalog, list, canvas, theme).
  Run on the iteration-2 build.
- Profiled sanity (`CPUI_PAINT_PROFILE=1`): counters identical
  before/after (see §2). `CPUI_INK_PROBE=1` reproduces the §1
  numbers on the after build.

## 6. Anti-aliasing / clipping edge cases checked

- Sub-pixel glyph positions / fractional advances: `ox`/`oy`
  truncation is untouched (shared code path); only the per-pixel
  blend body changed.
- cov == 0 and cov == 255: cov == 0 cells are skipped before
  the blend (as before); cov == 255 takes the same direct-write
  identity (`cov_a == 255`). Verified exhaustively over all 256
  byte values for the `cov_i == b` round-trip.
- `colour.a != 255`: kept exactly (lookup path), even though
  text colours in this codebase are opaque; snapshots do not
  exercise it, but the code path is identical by construction.
- Glyphs clipped by the frame edge: the caller clip-checks
  `px`/`py` before every write, exactly as the old loop did;
  the probe measured 53.5 x-clipped cells/frame in list.
- Bitmap-font fallback (FreeType unavailable): `frame_t.text`
  keeps its own per-bit `fill_rect` path, untouched; `text_ft`
  is only reached when FreeType is available.
- Negative coverage cannot occur: cov bytes are in [0, 255] and
  `b > 0` is checked before blending.
