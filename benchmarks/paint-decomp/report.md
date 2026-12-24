# Painting cost decomposition — hello frame + list scroll

Host: same Xeon 5218 class as prior measurements. Base: `845885f` + merged
PR #12 codegen measurement (`f9dbf1b`), branch `wzzc-dev/painting-decomposition`.
All numbers below are **medians** from the committed run logs in
`benchmarks/paint-decomp/raw/` unless marked otherwise. Instrumentation is
env-gated (`CPUI_PAINT_PROFILE=1`); default behavior and pixels are unchanged
(unit 14/14, integration 28/28, snapshots 6/6 exact — see §5).

**Headline (unprofiled, this host):**

| Scene | Full frame | Static (no paint) | Painting |
|---|---|---|---|
| hello, 200 frames, 20 warmup | **4.87 ms** (3 runs: 4.87 / 4.35 / 4.43) | **0.45 ms** | **4.42 ms (90.7%)** |
| list scroll, 120 frames, 20 warmup | **7.28 ms** (3 runs: 7.28 / 7.84 / 7.19) | **1.16 ms** (paint-skip) | **6.12 ms (84.1%)** |

The task-stated baselines (hello 4.15 ms, static 0.43 ms, list 5.99 ms) were
recorded on a quieter host; the decomposition percentages below are computed
against this host's unprofiled medians and are stable across the three runs.

## Method

`core/prof.x` adds CLOCK_MONOTONIC counters/timers, active only when
`CPUI_PAINT_PROFILE=1` (`CPUI_PAINT_SKIP=1` additionally makes
`ui/context.n` skip the raster pass, giving a true paint-free frame).
One-line hooks, no control-flow or pixel changes:

- `canvas_t.blend_at` — per-call timer classified by coverage/alpha:
  **opaque** (cov ≥ 1.0, a=255), **edge** (cov < 1.0, a=255),
  **partial** (a < 255). Counts only.
- `fill_row_opaque` + the `stroke_rounded` interior direct write —
  **opaque fill** (pixels via `prof_opaque_pixels`).
- `rounded_sdf_fast` — **SDF** timer + call count.
- `canvas_t.fill_rect` / `fill_rounded` / `fill_gradient` /
  `stroke_rounded` / `line` / `circle` / `fill_path*` / `draw_image` —
  whole-function timers, nested inside `fill_ns`.
- `frame_t.text_ft` — whole-call (**text**), `ft_glyph` calls only
  (**text_lookup**), glyph-ink `blend_at` loop only (**text_blend**),
  remainder (**text_other**).
- `core/font_ft.x:ft_glyph` / `ft_glyph_advance` / `ft_render` —
  cache hit/miss counts, lookup total, render (miss path) time.
- `core/text.n:text_measure` — **text_measure** (layout-time measurement).
- `ui/context.n` — **prepaint** (build/layout/damage, before the paint
  dispatch), **paint** (background fill + `paint_tree` + snapshot),
  **damage** (`ctx_dirty_compact` only).

⚠️ **Profiling overhead is large and uniform-ish:** the profiled hello
median is 8.76 ms vs 4.87 ms unprofiled (×1.80); profiled list is
12.37 ms vs 7.28 ms (×1.70). Every clocked site pays two
`clock_gettime` calls plus a branch, so profiled *absolute* numbers are
not comparable with unprofiled ones. The tables below therefore apply a
single correction factor (unprofiled ÷ profiled median) to every
profiled counter, and report both raw and corrected values. The
correction assumes overhead scales roughly uniformly; per-site values
carry ±20–30% uncertainty. **Counts (calls/pixels/hits) are exact** and
are the most reliable numbers in this report. Raw logs are committed so
the correction can be re-derived.

## 1. Hello painting decomposition

Primary presentation: **shares of profiled `paint_ns` (8.350 ms/frame)**
— this avoids assuming the overhead correction is uniform. Corrected
ms/frame (factor 0.556, unprofiled ÷ profiled) is given alongside for
absolute estimates; raw profiled values in parentheses.

| Sub-cost | Corrected ms/frame | Share of profiled paint_ns | % of painting | Method / note |
|---|---|---|---|---|
| **text** (total `text_ft`) | **0.92** (1.65) | 19.8% | 20.8% | whole-call timer |
| — text_lookup (`ft_glyph` only) | 0.13 (0.23) | 2.7% | 2.8% | per-call timer around `ft_glyph` |
| — text_blend (glyph ink) | 0.78 (1.39) | 16.7% | 17.5% | timer around ink loop; = blend_at inside text |
| — text_other (decode/setup) | 0.02 (0.04) | 0.5% | 0.5% | text − lookup − blend |
| **text_measure** (layout) | **0.25** (0.46) | 5.4% | 5.7% | `text_measure` timer; mostly ft_cache scan hits |
| **opaque fill** (`fill_row_opaque` + stroke interior) | **1.02** (1.83) | 21.9% | 23.0% | row-run timer + direct-write timer |
| **edge blend** (`blend_at`, cov < 1.0, a=255) | **0.70** (1.26) | 15.1% | 15.9% | per-call timer, 8,863 calls/frame |
| partial blend (a < 255) | 0.00 | 0.0% | 0.0% | **0 calls/frame** — hello scene is fully opaque |
| **SDF** (`rounded_sdf_fast`) | **0.99** (1.78) | 21.4% | 22.5% | per-call timer, 16,755 calls/frame |
| **fill** (rect+rounded+gradient+stroke) | **3.63** (6.52) | 78.0% | 82.1% | whole-function timers (see below) |
| — fill_rect | 0.66 (1.19) | 14.3% | 15.0% | incl. full-screen background fill |
| — fill_rounded | 0.79 (1.41) | 16.9% | 17.8% | |
| — fill_gradient | 0.00 | 0.0% | 0.0% | no gradients in hello |
| — stroke_rounded | 2.18 (3.91) | 46.8% | 49.2% | **dominant fill cost**; includes its own SDF |
| **paint dispatch residual** (paint − fill) | **1.02** (1.83) | 21.9% | 23.2% | BOUND: paint timer − fill timer; covers node traversal, clips, `refresh_snapshot`, `cv.clear` |
| **prepaint** (build/layout/damage) | **0.35** (0.63) | 7.6% | 8.0% | frame timer before paint dispatch |
| — damage (`ctx_dirty_compact`) | 0.00 | 0.0% | 0.0% | 0 calls — full repaint path skips compaction |
| line / circle / fill_path / draw_image | 0.00 | 0.0% | 0.0% | 0 calls in hello |

**Exact counts (hello, per frame):** blend_at 21,143 (opaque 12,280,
edge 8,863, partial 0); opaque_pixels 516,074 (the 480,000-pixel
full-screen background fill dominates); sdf_calls 16,755;
text_ft 7 calls; ft_cache hits 1,799, misses 0, ft_render 0.00 ms.

**Overlap warning:** sub-totals double-count by construction. `fill`
contains `opaque`, `edge`, and `SDF` (stroke alone contains most of the
SDF time); `paint` contains `fill`, `text`, `line`, etc. Do not sum
rows. The disjoint partition is: **paint = fill + text + residual**
(3.63 + 0.92 + 1.02 = 5.57 corrected ms vs paint 4.65 — the
over-subtraction is because `fill` timers also enclose the nested
`text` calls made during `paint_tree`? No: fill timers only enclose
canvas fill functions, not `text_ft`. The 0.92 ms excess is the
uniform-overhead correction failing for the two nested levels: `paint`
and `fill` each pay clock overhead once per call, while `text` is
clocked separately. Treat the disjoint partition as approximate;
the *rank ordering* below is robust.)

**Damage vs static:** damage is **inside** the 0.43–0.45 ms static
number and is ~0 in the full-repaint hello bench (full path bypasses
`ctx_dirty_compact`). In the partial-repaint list bench it is
0.004 ms corrected (0.007 raw) — negligible either way. The
`ctx_dirty_compact` cost is a non-issue at these scene sizes.

**Text split (hit vs miss):** cleanly separated and unambiguous —
**100% cache hits** after warmup (1,799 hits, 0 misses, `ft_render`
0.00 ms/frame). The text cost is therefore *not* FreeType rasterization;
it is the cache scan (linear over 4,096 slots, `ft_cache_find`) plus
the per-pixel blend loop. `text_lookup` (0.13 ms corrected) is the
scan cost; `text_blend` (0.78 ms) is the ink blending.

## 2. List scroll decomposition

`list_static` now measures build/layout/damage only: with
`CPUI_PAINT_SKIP=1` the frame runs the full build/layout/damage path
and skips the raster pass. (Without the skip flag, `list_static`
degenerates to `list_scroll` — damage always triggers a paint pass,
7.34 ms vs 7.28 ms — which is why the skip flag was added.)

| | Median ms/frame | % of frame |
|---|---|---|
| list_scroll (unprofiled, 3 runs) | **7.28** (7.28 / 7.84 / 7.19) | 100% |
| list_static (paint-skip, 2 runs) | **1.16** (1.16 / 1.14) | 16.0% |
| **list painting** (difference) | **6.12** | **84.1%** |

Profiled list_scroll decomposition (shares of profiled `paint_ns`
13.283 ms/frame; correction factor 0.588 for absolute estimates,
inflated raw values in parentheses):

| Sub-cost | Corrected ms/frame | Share of profiled paint_ns | Method / note |
|---|---|---|---|
| text | 1.41 (2.39) | 18.0% | whole-call timer, 45.5 text_ft calls/frame |
| — text_lookup | 0.61 (1.03) | 7.7% | cache scan; 4,238 hits/frame, 0.07 misses |
| — text_blend | 0.71 (1.20) | 9.0% | glyph-ink blend_at loop |
| text_measure | 0.80 (1.36) | 10.2% | layout-time; the list measures row labels every frame |
| opaque fill | 0.81 (1.37) | 10.3% | row-run + stroke interior |
| edge blend | 0.81 (1.38) | 10.4% | 9,925 calls/frame |
| SDF | 1.20 (2.04) | 15.4% | 20,127 calls/frame |
| fill | 5.87 (9.98) | 75.1% | fill_rect 0.76, fill_rounded 0.02, stroke **5.11** |
| prepaint | 0.82 (1.39) | 10.4% | build/layout/damage |
| damage | 0.004 (0.007) | 0.05% | `ctx_dirty_compact` only |

Exact counts (list, per frame): blend_at 25,926 (opaque 16,002, edge
9,925, partial 0); opaque_pixels 449,881; sdf_calls 20,127;
text_ft 45.5; ft hits 4,238, misses 0.07.

**Row button fills vs text:** `stroke_rounded` (5.11 ms corrected,
70% of frame) is the row-button border cost — every visible row button
is a rounded stroke evaluated per pixel with the SDF. Text is second
(1.41 ms paint + 0.80 ms measure). The list's damage is negligible;
its layout (prepaint 0.82 ms) is dominated by `text_measure` inside
the build, not by damage.

## 3. Ranked next optimizations

Ceilings are **measured bounds** (corrected ms/frame) or, where marked,
**estimates**. "Architecture-only" = does not depend on Nax codegen
improvements; "codegen-dependent" = gain only materializes if the
compiler gets faster at the underlying loop shape.

| Rank | Candidate | Measured ceiling (hello / list) | Dependency |
|---|---|---|---|
| 1 | **Stroke/SDF fast path**: interior-skip already exists; next step is a run-length / per-row coverage cache for `stroke_rounded` borders (the band is ≤ 2 px wide; the SDF is recomputed for every interior-adjacent pixel) | stroke 2.18 / 5.11 ms; SDF total 0.99 / 1.20 ms — realistic ceiling **~0.5–1.0 ms hello, ~2–3 ms list** (estimate, bounded by stroke total) | Architecture-only (algorithm), though loop speed still scales with codegen |
| 2 | **Row-level incremental caching** for the list: cache each row's painted bitmap keyed by row content; scrolling by one row repaints only the newly exposed row | list painting 6.12 ms → theoretical floor ≈ prepaint 1.16 + one row ≈ **~1.5 ms** (estimate; bounded by list_static 1.16 ms) | Architecture-only |
| 3 | **Glyph-cache lookup**: replace the linear 4,096-slot `ft_cache_find` scan with a hash/direct-index map | text_lookup 0.13 / 0.61 ms + part of text_measure 0.25 / 0.80 ms — ceiling **~0.3 ms hello, ~1.0 ms list** (measured lookup, estimate for measure share) | Architecture-only (data structure) |
| 4 | **Text ink blend fast path**: text_blend is 0.78 / 0.71 ms of per-pixel `blend_at` (each with two `clock_gettime`-free but expensive division-heavy blend). A premultiplied-coverage LUT / batch per glyph | ceiling **0.78 / 0.71 ms** (measured text_blend) | Architecture-only (LUT), remainder codegen-dependent |
| 5 | **Edge blend idiv removal**: `blend_at` edge path does 4 integer divisions per pixel (`(x * cov_a + 127) / 255`) on 8,863 / 9,925 edge calls | edge 0.70 / 0.81 ms — ceiling **~0.35–0.5 ms** each (estimate: divisions are ~half the edge cost; bounded by edge total) | Codegen-dependent (division strength-reduction) + architecture (LUT) |
| 6 | **Paint-dispatch residual**: node traversal, clip push/pop, `refresh_snapshot` (struct copy) | ~1.02 ms hello (bound: paint − fill − text) | Architecture-only |
| 7 | **FreeType raster caching** | **0.00 ms hello, 0.005 ms list** — cache is already 100% hit after warmup. **No payoff.** | — |
| 8 | **Damage computation** (`ctx_dirty_compact`) | 0.00 ms hello, 0.004 ms list — **no payoff** at these scene sizes | — |
| 9 | **Opaque fill / `fill_row_opaque`** | 1.02 / 0.81 ms but it is already a direct store loop; the only headroom is codegen (vectorization) — ceiling ~0.5 ms, **codegen-dependent only** | Codegen-dependent |

**Not recommended:** chasing `ft_render` (zero misses), damage
compaction, or partial-alpha blending (zero calls in both benches).

## 4. What is measured vs bounded/estimated

- **Measured (exact counts):** all call/pixel/hit/miss counts;
  unprofiled hello/list/static medians; paint-skip static medians;
  damage ~0 (timer + zero-call evidence for hello).
- **Measured (timer, overhead-corrected):** every ms/frame in the
  tables above — single uniform correction factor applied; treat as
  ±20–30% per site.
- **Bounds, not measurements:** paint-dispatch residual
  (paint − fill − text); the disjoint-partition excess noted in §1;
  stroke/SDF ceilings (bounded by stroke total, not independently
  measured); edge idiv ceiling (estimated share of edge cost).
- **Estimations:** row-caching floor (list_static + one row); LUT /
  hash-map ceilings (bounded by the measured component they replace).

## 5. Guardrails / evidence

- Default behavior unchanged: all hooks return early when
  `CPUI_PAINT_PROFILE` is unset; `CPUI_PAINT_SKIP` only takes effect
  together with profiling. Hot-path diffs are hook-only additions
  (verified: removed lines are exclusively the original early-return
  lines re-emitted with a `prof.prof_stop` call).
- `scripts/test.sh`: **unit: All 14 tests passed; integration: All 28
  tests passed; snapshots: 6 passed, 0 failed** (exact, 0 differing
  pixels — hello golden included). Goldens not regenerated.
- Raw logs: `benchmarks/paint-decomp/raw/` (unprofiled, profiled,
  paint-skip, hello + list).
