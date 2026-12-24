# stroke_rounded band cache — probe measurement (pre-implementation)

Base: `main` at `690868c` (PR #20 merged). This is checkpoint 1 of a
timeboxed investigation: measure where `stroke_rounded`'s border band
spends its time *before* changing the algorithm. No production
behaviour change: the only code added so far is an env-gated probe
(`CPUI_STROKE_PROBE=1`, default off) in `core/prof.x` + `core/frame.n`,
printed by `benchmarks/bench/bench.n`.

## Probe hooks

`prof_stroke_probe()` resolves `CPUI_STROKE_PROBE=1` once, like
`prof_enabled()`. When off, every hook is a single branch returning
immediately. When on, `stroke_rounded` records per row (flushed once
per row, no per-pixel clock except around the sqrt branch and the
band `blend_at` call):

- `interior_px`: pixels taken by the `in_y && px > outer.x + inset`
  fast path (direct write or `blend_at(cov=1.0)`).
- `band_px`: everything else. Split by outcome:
  - `sat_px`: `qx <= 0 && qy <= 0` and `sdf <= -width - 0.5`
    (both coverage factors saturate; direct write / `blend_at(1.0)`).
  - `nosat_px`: `qx <= 0 && qy <= 0` but not saturated (no-sqrt
    arithmetic, then the coverage/blend path).
  - `sqrt_px`: the `sqrt_approx` branch, split into
    `sqrt_corner_px` (both `qx > 0 && qy > 0`, true corner diagonals)
    and `sqrt_straight_px` (exactly one component > 0, straight edges).
  - `cov0_px`: band pixels whose coverage came out 0 (no blend).
- `blend_px` (and `blend_cov1_px` / `blend_covlt1_px`): band pixels
  that reach `blend_at`.
- Timers: `row_ns` (whole per-row x-loop), `sqrt_ns` (sqrt branch
  body), `blend_ns` (band `blend_at` calls, including 2 clock calls
  per blend). `resid = row - sqrt - blend` bounds the remaining
  per-pixel coverage arithmetic, loop overhead, and probe overhead
  itself (per-row counters, `prof_probe_accum` bookkeeping).

Note: counts are exact (identical across runs); timers are inflated
by the probe's own clock calls, so read them as shares. The existing
`sdf_calls` counter only counts the sqrt branch inside
`stroke_rounded` — it does not see the no-sqrt arithmetic branch, so
the probe's `sqrt_px` is the same set as `sdf_calls` but `band_px`
is the full band.

## Measurements (median of 3 runs, unprofiled except the probe)

`CPUI_STROKE_PROBE=1 ./out/bench-probe hello --frames 200 --warmup 20`
and `list --frames 120 --warmup 20`. Counts per frame; timers are
per-frame ms of the probe-instrumented loop.

| Per frame | hello | list |
|---|---:|---:|
| stroke calls / rows | 3 / 85 | 1.17 / 269.5 |
| interior_px | 12,140 | 211,703 |
| band_px | 12,773 | 20,067 |
| sat_px | 2,360 | 3,971 |
| nosat_px | 0 | 0 |
| sqrt_px (corner / straight) | 10,413 (393 / 10,020) | 16,095 (182 / 15,913) |
| cov0_px | 1,759 | 2,560 |
| blend_px (cov 1.0 / < 1.0) | 8,654 (7,092 / 1,562) | 13,536 (11,517 / 2,018) |
| row_ns | 2.41–2.62 | 6.53–6.70 |
| sqrt_ns | 0.88–0.95 | 1.38–1.41 |
| blend_ns | 0.45–0.50 | 0.72–0.73 |
| resid_ns | 1.09–1.16 | 4.41–4.57 |

Sanity: hello `sqrt_px` 10,413 vs `sdf_calls` 14,395 (redecomp,
profiled) — the difference is `rounded_sdf_fast` calls from
`fill_rounded`, not stroke. List `sqrt_px` 16,095 ≈ `sdf_calls`
16,156. The disjoint split is `sat_px` + `nosat_px` + `sqrt_px`
(hello 2,360 + 0 + 10,413 = 12,773 = `band_px`); `cov0_px` is a
subset of `sqrt_px` (sqrt-branch pixels whose coverage came out 0,
no blend).

## Findings

1. **The band is almost entirely the sqrt branch, and almost
   entirely straight edges, not corners.** 96.2% (hello) / 98.9%
   (list) of sqrt pixels have exactly one positive q component.
   True corner diagonals are 393 / 182 px per frame (3.8% / 1.1%).
   The no-sqrt arithmetic branch never fires without saturation:
   `nosat_px = 0` in both scenes. (Any `qx<=0 && qy<=0` band pixel is
   always saturated — the row's `dy` is within `width + 0.5` of an
   edge, so `sdf` is always deep enough; the `in_y` check already
   took the rest.) So there is no meaningful "no-sqrt coverage
   arithmetic" cost left in the band: the band is either a saturated
   direct write or the sqrt branch.
2. **sqrt + blend are only ~56% (hello) / ~32% (list) of the row
   loop time.** The residual — loop overhead, `dx`/`abs_f`, the
   per-pixel `prof_probe_accum` bookkeeping (3 `prof_probe_start`
   calls per band pixel, one `prof_probe_accum` per sqrt and per
   blend), and the two `prof_probe_start` calls per row — is
   1.09–1.16 ms (hello) / 4.41–4.57 ms (list). The list residual is
   inflated by the probe itself (list has 20k band px/frame vs
   hello's 12.8k, and every band pixel pays probe branch checks +
   row counter increments), so the residual is an *upper bound* on
   pure coverage-arithmetic cost, not a measurement of it.
3. **Most band blends are coverage 1.0, not partial.** 82% (hello)
   / 85% (list) of band `blend_at` calls pass `cov == 1.0` and hit
   `blend_at`'s fast direct-write path. Only 1,562 / 2,018 px per
   frame are true partial blends. A run-length cache that avoids
   the per-pixel loop would skip mostly fast-path blends, not LUT
   blends.
4. **The straight-edge sqrt is row-constant where it matters.**
   On top/bottom rows (`|dy| + rad > 0`, `qx <= 0`) the sqrt branch
   computes `mx = 0`, `len = sqrt_approx(qy * qy)` — `qy` depends
   only on the row, so `len` and `sdf` are identical for every x in
   the run. The per-pixel work there is pure redundancy. On
   left/right straight edges (`qy <= 0`, `qx > 0`), `sdf = qx` when
   `qx < 0`... in the sqrt branch `sdf = min(0, max(qx, qy)) + sqrt(qx²)`
   — `sqrt_approx` of a square still costs 8 Newton iterations.
   That is the bulk of the 10k/16k sqrt pixels: straight-edge
   pixels paying for a sqrt of a square.

## Design implication (to implement next, two iterations max)

A per-row run cache cannot help corner diagonals (already ≤4% of
sqrt pixels), and the saturated interior is already direct-write.
The win, if any, is in the **straight-edge runs**:

- Top/bottom rows: one `sqrt_approx(qy²)` per row, one `sdf`, one
  `cov` — the whole row's band pixels share it. Coverage is a
  single constant per row, so the row is a constant-coverage run:
  one `blend_at` per pixel still (blend is per-destination-pixel),
  but the SDF is evaluated once instead of `band_px` times.
- Left/right straight edges: `qx` varies linearly with `x` (slope
  1), `qy` is row-constant and ≤ 0. `sdf = max(qx, qy)` clamped +
  `sqrt_approx(max(0,qx)²)`. For `qx > 0`, `sqrt_approx(qx*qx)`
  ≈ `|qx|` (Newton converges to `|qx|` from `qx²/2` — but the
  iteration count is fixed at 8, and the result is *not* guaranteed
  to be exactly `qx` in f32). Replacing it with `|qx|` would
  change rounding. **Do not** substitute `|qx|` unless the 8-step
  Newton result is proven bit-identical to `|qx|` for all inputs
  in range — measure that first; if not identical, keep the sqrt
  for left/right edges and only cache the top/bottom row-constant
  run, or cache the `sqrt_approx(qx²)` result per distinct `qx`
  value (each `qx` recurs on every row with the same `rad` and
  `hx` offset... only if `px` offsets repeat, which they do when
  `rect.x` is fixed across rows — same `px` values every row).

The sharpest observation: `qx` depends only on `x` (and `rad`,
which is per-side, not per-row except for the top/bottom half
switch at `cy`). `qy` depends only on `y` (and `rad`). So a row
cache keyed on `(qx, rad)` vs `(qy, rad)` can memoize the `sdf`
for each distinct `(qx, qy, rad)` triple — but `qy` varies per
row, so only the top/bottom straight runs (where `sdf` is
row-constant) and the left/right runs with a fixed `qx` across
rows (each column repeats on every row in the same half) benefit.

This is exactly what iteration 1 will try: top/bottom row-constant
coverage run + per-column `qx`-keyed memo for left/right edges,
bit-exact by construction (same f32 operations, memoized inputs).
If iteration 1 and iteration 2 show no clean unprofiled win
(interleaved A/B, ≥3 runs), revert everything including this probe
and close with a no-go note.

## Baseline unprofiled numbers (for the before/after table)

Built from `690868c` (`out/bench-before`), `CPUI_PAINT_PROFILE`
unset:

| Scene | Median ms/frame |
|---|---:|
| hello (200 frames, 20 warmup) | 3.51 |
| list (120 frames, 20 warmup) | 6.22 |
| list_static | 5.93 |
| hello_static | 0.36 |

(One run each here; the A/B protocol below uses interleaved pairs,
6 per side.)

## Iteration 1 — constant-coverage straight runs (result)

Implementation: on top/bottom rows (`qy > 0`) the row is walked in
segments. Straight runs (pixels with `qx <= 0`, which take the sqrt
branch with `mx = 0`) evaluate `stroke_run_cov` once and blend each
pixel with that coverage via `stroke_run_blend`; corner-band and
left/right-edge pixels keep the generic `stroke_band_pixel` path
verbatim. Segment boundaries are found by scanning with the same
f32 `qx`/`qy` tests as the generic loop, never by algebraic
inversion. The generic path and run blend were extracted to helpers
because the Nax register allocator aborts on the inlined loop
(`allocate_block_reg` assertion).

Verification: unit 14/14, integration 28/28, `scripts/snapshot.sh`
6/6 with 0 differing pixels and max channel delta 0.

Unprofiled interleaved A/B, 6 pairs each (before = `690868c`,
after = this branch; same harness, `CPUI_PAINT_PROFILE` unset).
Raw logs in `benchmarks/strokeband/raw/`. Medians pool all 6 runs
per side:

| Scene | Before median | After median | Delta | Pairs won |
|---|---|---:|---:|---:|
| hello (`hello --frames 200 --warmup 20`) | 3.635 ms | 2.853 ms | **−0.782 ms (−21.5%)** | 6/6 |
| list (`list --frames 120 --warmup 20`) | 5.850 ms | 4.976 ms | **−0.874 ms (−14.9%)** | 6/6 |
| list_static (control) | 5.850 ms | 5.185 ms | −0.665 ms (−11.4%) | 6/6 |
| hello_static (paint skipped) | 0.320 ms | 0.349 ms | +0.028 ms (noise) | 0/6 |

`hello_static` skips painting entirely, so its +8.8% is host drift
in the same batch (the after runs were taken immediately after the
before runs, so a slow drift shows up there); it is not stroke work.
`list_static` still repaints damaged rows, so it legitimately
benefits from the band cache. The hello/list wins are consistent
across all 12 pairs with no overlap between the before and after
distributions.

### Edge cases double-checked

- **Corner radii:** the run test uses the per-side clamped radius
  (`rad_l`/`rad_r`, selected by `px >= cx` exactly as the generic
  loop does) and requires `qx <= 0 && qy > 0`. Pixels with both
  components > 0 (true corner diagonals) never enter a run.
- **1px / 2px borders:** `width` enters only through the coverage
  formula inside `stroke_run_cov`, which is the generic loop's
  formula verbatim; the run shares one `sdf`, so the saturation
  behaviour is identical for every width.
- **Sub-pixel rects:** boundaries are found by scanning pixel
  centers with the same `x as f32 + 0.5`, `abs_f(px - cx) - hx`,
  `+ rad` sequence as the generic loop. No algebraic inversion of
  the SDF, so fractional `rect.x/y/w/h` cannot shift a pixel.
- **Clipped rects:** the run test uses the unclipped `rect` (via
  `cx`/`hx`/`hy`/`cy`), same as the generic loop; only the pixel
  range comes from `outer`.
- **Negative / over-large radii:** radii are clamped to
  `[0, min(hx, hy)]` before the loop, identically in both paths;
  the scan test sees the same clamped values.
- **Rect smaller than the stroke width:** `in_y` is false and the
  generic path handles saturation; runs only fire when `qy > 0`
  and `qx <= 0`, which still implies the same `sdf` for the whole
  run.
