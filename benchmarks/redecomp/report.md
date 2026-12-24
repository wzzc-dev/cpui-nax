# Painting cost re-decomposition — current main (36b6385)

Re-run of the env-gated profiler (`core/prof.x`, `CPUI_PAINT_PROFILE=1`,
`CPUI_PAINT_SKIP=1` for the paint-free baseline) after the ranked list in
`benchmarks/paint-decomp/report.md` was exhausted (#15 stroke/SDF, #16 blend
/255 LUT, #17 row-cache no-go, #18 glyph-cache hash, #19 paint-dispatch
no-win). Measurement only — no production code, bench, golden, or test
changes. Base: `main` tip `36b6385` (PR #19 merged). All numbers are
**medians of 3 runs** unless marked otherwise; raw logs are committed in
`benchmarks/redecomp/raw/`.

**Headline (unprofiled, this host):**

| Scene | Full frame | Paint-free | Painting |
|---|---|---|---|
| hello, 200 frames, 20 warmup | **3.67 ms** (3.59 / 3.67 / 3.96) | **0.30 ms** (hello_static) | **3.37 ms (91.9%)** |
| list scroll, 120 frames, 20 warmup | **6.41 ms** (5.66 / 6.41 / 6.91) | **0.85 ms** (list paint-skip) | **5.56 ms (86.7%)** |

vs the old decomposition (base `845885f`): hello 4.87 → 3.67 ms,
list 7.28 → 6.41 ms. The drop is partly real (#15/#16/#18) and partly
host/load variance — the unprofiled spreads here (±0.19 ms hello,
±0.63 ms list) are wider than the old run's, so do not attribute the
whole delta to the optimizations.

## Method

Same harness and hooks as `benchmarks/paint-decomp/report.md`:

- Build: `./scripts/build.sh benchmarks/bench/bench.n <bin>` (pinned Nax
  v0.7.4 via `scripts/nax.sh`).
- Unprofiled: `<bin> hello --frames 200 --warmup 20`,
  `<bin> list --frames 120 --warmup 20`.
- Profiled: `CPUI_PAINT_PROFILE=1` on the same commands.
- Paint-skip baseline: `CPUI_PAINT_PROFILE=1 CPUI_PAINT_SKIP=1` on the
  same commands (raster pass skipped; build/layout/damage still run).
- 3 runs of each variant (18 invocations total). Profiled per-site
  values below are the median of the 3 runs' totals divided by frame
  count. Counts (calls/pixels/hits) are exact and identical across runs.

⚠️ **The profiled-overhead correction is unstable this round, and
per-site absolutes should be treated accordingly.** Profiled ÷
unprofiled median is **1.89× for hello** (6.95 vs 3.67 ms) but only
**1.58× for list** (10.09 vs 6.41 ms) — the old report measured 1.80×
and 1.70×. A single uniform factor (hello 0.528, list 0.635) is still
applied below for absolute estimates, but carry **±25–30% uncertainty**
per site. The reliable presentation is the **share of profiled
`paint_ns`** plus exact counts plus the unprofiled paint-skip deltas
(hello 3.37 ms, list 5.56 ms of painting). Corrected `prepaint` vs the
paint-free baseline cross-checks well (hello 0.24 vs 0.30 ms static;
list 0.68 vs 0.85 ms skip), which bounds how wrong the factors can be.

## 1. Hello painting decomposition

Primary presentation: **shares of profiled `paint_ns` (6.529 ms/frame)**.
Corrected ms/frame uses factor 0.528 (unprofiled ÷ profiled); raw
profiled values in parentheses.

| Sub-cost | Corrected ms/frame | Share of profiled paint_ns | % of painting | Method / note |
|---|---|---|---|---|
| **text** (total `text_ft`) | **0.64** (1.22) | 18.7% | 19.1% | whole-call timer, 7 calls/frame |
| — text_lookup (`ft_glyph` only) | 0.10 (0.19) | 2.9% | 3.0% | per-call timer; hash index (#18) |
| — text_blend (glyph ink) | 0.53 (1.00) | 15.3% | 15.6% | timer around ink loop |
| — text_other (decode/setup) | 0.02 (0.03) | 0.5% | 0.5% | text − lookup − blend |
| **text_measure** (layout) | **0.13** (0.25) | 3.9% | 4.0% | `text_measure` timer |
| **opaque fill** (`fill_row_opaque` + stroke interior) | **0.84** (1.59) | 24.4% | 25.0% | 518,434 px/frame (480k = full-screen bg) |
| **edge blend** (`blend_at`, cov < 1.0, a=255) | **0.38** (0.73) | 11.1% | 11.4% | 8,863 calls/frame, 82 ns/call raw |
| partial blend (a < 255) | 0.00 | 0.0% | 0.0% | **0 calls/frame** |
| **SDF** (`rounded_sdf_fast`) | **0.74** (1.39) | 21.4% | 21.8% | 14,395 calls/frame (was 16,755) |
| **fill** (rect+rounded+gradient+stroke) | **2.74** (5.19) | 79.5% | 81.3% | whole-function timers |
| — fill_rect | 0.59 (1.12) | 17.1% | 17.5% | incl. full-screen background fill |
| — fill_rounded | 0.65 (1.24) | 18.9% | 19.4% | |
| — fill_gradient | 0.00 | 0.0% | 0.0% | no gradients in hello |
| — stroke_rounded | 1.50 (2.83) | 43.4% | 44.4% | **dominant fill cost**; includes its own SDF |
| **paint dispatch residual** (paint − fill − text) | **0.06** (0.12) | 1.9% | 2.0% | BOUND; old report said 1.02 ms — see §3 |
| **prepaint** (build/layout/damage) | **0.24** (0.46) | 7.0% | 7.2% | ≈ hello_static 0.30 ms |
| — damage (`ctx_dirty_compact`) | 0.00 | 0.0% | 0.0% | 0 calls — full repaint path |
| line / circle / fill_path / draw_image | 0.00 | 0.0% | 0.0% | 0 calls in hello |

**Exact counts (hello, per frame):** blend_at 18,783 (opaque 9,920,
edge 8,863, partial 0); opaque_pixels 518,434; sdf_calls 14,395;
text_ft 7 calls; ft_cache hits 1,799, misses 0, ft_render 0.00 ms.

The disjoint partition now **closes**: fill 2.74 + text 0.64 + residual
0.06 = 3.45 corrected ms vs paint 3.45 corrected ms (6.529 × 0.528).
The old report had a 0.92 ms excess here; that excess was nested-hook
overhead misattributed to the residual, not real dispatch work.

## 2. List scroll decomposition

| | Median ms/frame | % of frame |
|---|---|---|
| list_scroll (unprofiled, 3 runs) | **6.41** (5.66 / 6.41 / 6.91) | 100% |
| list paint-skip (profiled + skip, 3 runs) | **0.85** (0.85 / 0.85 / 0.87) | 13.3% |
| **list painting** (difference) | **5.56** | **86.7%** |

Note the paint-skip baseline here is profiled (skip only takes effect
with profiling on), so 0.85 ms is inflated by hook overhead relative to
the unprofiled static path; the unprofiled `list_static` mode in the
same binary measures build/layout with a partial repaint and is not
paint-free. The 0.85 ms figure is the paint-free bound, consistent with
profiled `prepaint` 0.68 ms corrected.

Profiled list_scroll decomposition (shares of profiled `paint_ns`
10.856 ms/frame; correction factor 0.635 for absolute estimates,
inflated raw values in parentheses):

| Sub-cost | Corrected ms/frame | Share of profiled paint_ns | Method / note |
|---|---|---|---|
| text | 1.19 (1.88) | 17.3% | whole-call timer, 45.5 text_ft calls/frame |
| — text_lookup | 0.54 (0.84) | 7.8% | hash-indexed `ft_glyph`; 4,238 hits/frame, 0.07 misses |
| — text_blend | 0.57 (0.89) | 8.2% | glyph-ink blend_at loop |
| — text_other | 0.09 (0.14) | 1.3% | remainder |
| text_measure | 0.36 (0.57) | 5.2% | layout-time; row labels measured every frame |
| opaque fill | 0.73 (1.15) | 10.6% | 453,618 px/frame |
| edge blend | 0.52 (0.82) | 7.5% | 9,925 calls/frame |
| SDF | 0.99 (1.56) | 14.4% | 16,156 calls/frame (was 20,127) |
| fill | 5.39 (8.50) | 78.3% | fill_rect 0.69, fill_rounded 0.01, stroke **4.69** |
| — stroke_rounded | 4.69 (7.39) | 68.1% | **dominant cost**; row-button borders, SDF per pixel |
| prepaint | 0.68 (1.07) | 9.8% | build/layout/damage |
| damage | 0.004 (0.007) | 0.06% | `ctx_dirty_compact` only |
| partial / gradient / line / circle / fill_path / draw_image | 0.00 | 0.0% | 0 calls / no gradients |

Exact counts (list, per frame): blend_at 21,955 (opaque 12,030, edge
9,925, partial 0); opaque_pixels 453,618; sdf_calls 16,156; text_ft
45.5; ft hits 4,238, misses 0.07, ft_render 0.003 ms corrected.

## 3. What contradicts the old decomposition

1. **Paint-dispatch residual: 1.02 ms hello → 0.06 ms corrected.**
   The old "residual" was mostly the nested-timer overhead excess
   (§1) plus pre-#15 stroke cost bleeding into the paint − fill
   difference. With #15/#16/#18 in place the partition closes and the
   residual is small in both scenes (list 0.31 ms corrected). This is
   consistent with #19 measuring dispatch as a no-win — there was
   little dispatch left to win.
2. **Stroke share fell only slightly** (hello 46.8% → 43.4% of paint;
   list 70% → 68.1%) while absolute stroke time fell a lot
   (hello 2.18 → 1.50 corrected; list 5.11 → 4.69). The #15 fast
   path removed work (sdf_calls 16,755 → 14,395 hello; 20,127 →
   16,156 list) but the per-pixel band evaluation is still the
   dominant cost in both scenes.
3. **Glyph-cache hash (#18) helped measure more than lookup.**
   text_lookup: hello 0.13 → 0.10, list 0.61 → 0.54 corrected.
   text_measure: hello 0.25 → 0.13, list 0.80 → 0.36 corrected —
   the hash index also serves the layout-time measurement path.
   Remaining lookup cost is chain-walk / hash computation, not a
   linear scan.
4. **Correction factor is less stable than the old report claimed**
   (1.89× hello / 1.58× list now vs 1.80× / 1.70× then). Per-site
   corrected absolutes carry ±25–30% uncertainty; shares, counts, and
   the paint-skip deltas are the numbers to rank on.
5. **text_blend did not shrink with the blend LUT (#16).** Hello
   0.78 → 0.53, list 0.71 → 0.57 corrected — the LUT removed the
   divisions, but the remaining cost is the per-pixel `blend_at`
   loop itself (hello 101 ns/non-edge-blend raw, list 74 ns raw),
   not arithmetic. A per-glyph batching / run-length approach is a
   different lever than the LUT.

## 4. NEW ranked candidate list (with measured ceilings)

Ceilings are measured bounds (corrected ms/frame, ±25–30%) or
estimates bounded by a measured component. **Tried** marks a candidate
already attempted in #15–#19.

| Rank | Candidate | Measured ceiling (hello / list) | Status / dependency |
|---|---|---|---|
| 1 | **Stroke/SDF band evaluation**: per-row coverage cache or band-specialized path for `stroke_rounded` (band ≤ 2 px; SDF recomputed per edge pixel). #15 hoisted constants + skipped sqrt for saturated pixels — band caching not done. | stroke total 1.50 / 4.69; SDF 0.74 / 0.99 (SDF is inside stroke). Realistic ceiling **~0.7–1.2 ms hello, ~2–3.5 ms list** (estimate, bounded by stroke total) | Partially tried (#15). Architecture-only |
| 2 | **Text ink blend batching**: per-glyph run-length / coverage-batch blend instead of per-pixel `blend_at`. The /255 LUT (#16) is done; the loop overhead is what remains. | text_blend 0.53 / 0.57 (measured) | LUT tried (#16); batching not tried. Architecture-only |
| 3 | **Glyph-cache residual**: direct-index / open-addressing to cut chain-walk + hash cost in `ft_glyph` and `text_measure`. Hash index (#18) done; remaining is the walk. | text_lookup 0.10 / 0.54 + part of text_measure 0.13 / 0.36 (measured bounds) | Partially tried (#18). Architecture-only |
| 4 | **Opaque fill / full-screen background fill**: `fill_rect` hello 0.59 (bg-dominated), opaque 0.84 / 0.73. Already a direct store loop (2.5–3.1 ns/px raw); headroom is mostly codegen (vectorization). | opaque 0.84 / 0.73; fill_rect 0.59 / 0.69 (measured) | Codegen-dependent only |
| 5 | **fill_rounded** (hello 0.65 corrected, SDF-evaluated): shares the SDF band cost with rank 1; any SDF band cache helps both. | fill_rounded 0.65 / 0.01 (measured) | Covered by rank 1 |
| 6 | **Paint-dispatch residual** | 0.06 / 0.31 (bound) | **Tried — #19 no-win.** Do not retry |
| 7 | **Row-level incremental paint cache** for the list | theoretical floor ≈ paint-skip 0.85 ms (estimate) | **Tried — #17 documented no-go.** Do not retry |
| 8 | **Damage computation, ft_render, partial-alpha blend** | 0.00 / 0.004; 0.00 / 0.003; 0 calls | **No payoff** — zero/near-zero measured |

**Not recommended:** dispatch restructuring (#19), row caching (#17),
chasing `ft_render` (0.07 misses/frame in list, 0 in hello), damage
compaction, or partial-alpha blending (zero calls in both benches).

## 5. What is measured vs bounded/estimated

- **Measured (exact counts):** all call/pixel/hit/miss counts
  (identical across the 3 runs); unprofiled hello/list/static medians;
  paint-skip medians; zero-call evidence for partial blend, damage
  (hello), gradient, line, circle, fill_path, draw_image.
- **Measured (timer, overhead-corrected):** every ms/frame in the
  tables — single per-scene factor, ±25–30% per site (see Method:
  factors 1.89× / 1.58× differ from each other and from the old run).
- **Bounds, not measurements:** paint-dispatch residual (paint − fill
  − text); stroke/SDF ceilings (bounded by stroke total, not
  independently measured); the share of text_measure attributable to
  cache lookup vs layout.
- **Estimations:** rank-1 realistic ceiling (band-caching efficiency
  not measured); row-cache floor (paint-skip + one row, from #17).

**Missing hooks (recorded, not added):** no hook separates stroke
interior direct-writes from edge-band work inside `stroke_rounded`
beyond the aggregate opaque/edge/SDF counters; no hook splits
`text_measure` into cache lookup vs layout arithmetic; no per-node
traversal counter (dispatch is only boundable as paint − fill − text).
If a future candidate needs these, add the hook then.

## 6. Guardrails / evidence

- No production code changes on this branch: the diff against `main`
  is `benchmarks/redecomp/` only (report + raw logs).
- `./scripts/nax.sh test tests/tests.n` → **All 14 tests passed.**
- `./scripts/nax.sh test tests/integration/integration.n` →
  **All 28 tests passed.**
- `./scripts/snapshot.sh` → **6 passed, 0 failed**, 0 differing pixels
  each. Goldens not regenerated.
- Host: Intel Xeon Gold 5218 @ 2.30 GHz, 32 cores, 64 GiB RAM,
  Linux 6.8.0-147-generic x86_64. Nax v0.7.4 pinned via
  `scripts/nax.sh`. FreeType static linking active (hits/misses
  reported, not bitmap fallback).
- Raw logs: `benchmarks/redecomp/raw/` — `hello-unprofiled-{1,2,3}`,
  `hello-profiled-{1,2,3}`, `hello-skip-{1,2,3}`,
  `list-unprofiled-{1,2,3}`, `list-profiled-{1,2,3}`,
  `list-skip-{1,2,3}` (18 files; profiled/skip logs include the
  `paint_profile` block, unprofiled logs contain no `paint_profile`
  lines, confirming hooks are inert by default).
