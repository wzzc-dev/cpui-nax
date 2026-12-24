# fill_rounded / full-screen background fill — probe measurement

Base: `main` at `9c5dcde` (PR #24 merged). Checkpoint 1 of the
investigation: measure where `fill_rounded`'s SDF pixels spend time and
whether the full-screen background already takes the direct-store path,
**before** changing any production code. No production behaviour
change: the probe is the new env-gated `CPUI_FILL_PROBE=1` hook
(`core/prof.x` + `core/frame.n`, default off), run on a bench binary
built from `9c5dcde`. Raw logs are committed in
`benchmarks/fillrounded/raw/`.

## Probe design

`CPUI_FILL_PROBE=1` is independent of `CPUI_PAINT_PROFILE`. Row-level
timers only (no clock call per pixel): whole x-loop (`row_ns`), the
`rounded_sdf_fast` call (`sdf_ns`), and the `blend_at` call
(`blend_ns`); `resid = row - sdf - blend` bounds the remaining
coverage/loop arithmetic. Timers include the probe's own clock calls,
so read them as shares, not absolutes. Counts are exact, and the probe
path makes the same calls in the same order as production, so pixels
are unchanged.

`fill_rounded` counters: calls/rows/px; straight-span px split by
opaque direct-write vs `blend_at(1.0)`; corner-band px (straight rows)
and full-row px (top/bottom radius bands); SDF px split by coverage
outcome (cov 0 / < 1 / == 1.0) and by `(qx, qy)` quadrant computed
with `rounded_sdf_fast`'s exact f32 sequence:

- **run**: `qx <= 0 && qy > 0` — top/bottom straight edges. `mx = 0`,
  so `len = sqrt_approx(qy*qy)` and `m` are row/rad constants: the
  whole run shares one SDF and one coverage (the stroke band cache's
  shape, `benchmarks/strokeband/`).
- **interior**: `qx <= 0 && qy <= 0` — no-sqrt fast branch.
- **diag**: `qx > 0 && qy > 0` — corner diagonals, genuinely per-pixel.
- **lr**: `qx > 0 && qy <= 0` — left/right edges (straight rows only
  reach these via the corner bands).

`fill_rect` counters: calls/rows/px; interior direct-write px
(`fill_row_opaque`), left/right edge px, generic px, and rows where
the whole row is interior.

## Probe numbers (per frame, this host)

| | hello | list |
|---|---|---|
| fill_rounded calls / rows / px | 4.0 / 118.0 / 27,916.0 | 3.5 / 15.2 / 60.7 |
| straight px (opaque / blend 1.0) | 23,934.0 (23,934.0 / 0.0) | 0.0 |
| corner-band px / full-row px | 1,420.0 / 2,562.0 | 0.0 / 60.7 |
| SDF px (cov 0 / < 1 / == 1.0) | 3,982.0 (97.0 / 1,790.0 / 2,095.0) | 60.7 (2.3 / 14.0 / 44.3) |
| quadrants: run (cov 1.0 / < 1) | 2,742.3 (962.5 / 1,779.8) | 0.0 |
| quadrants: interior (cov 1.0) | 143.0 (143.0) | 0.0 |
| quadrants: diag / lr | 603.9 / 891.0 | 23.5 / 37.6 |
| row_ms (sdf / blend / resid) | 1.248 (0.471 / 0.277 / 0.500) | 0.023 (0.009 / 0.004 / 0.011) |
| fill_rect calls / rows / px | 1.0 / 600.0 / 480,000.0 | 3.5 / 302.2 / 241,148.2 |
| fill_rect interior px / edge / generic | 480,000.0 / 0.0 / 0.0 | 237,943.3 / 28.0 / 3,176.9 |
| fill_rect full-interior rows / px | 600.0 / 480,000.0 | 267.2 / 229,763.3 |
| fill_rect row_ms (blend / resid) | 0.785 (0.000 / 0.785) | 0.916 (0.298 / 0.618) |

Cross-check against `CPUI_PAINT_PROFILE=1` on the same base: hello
`fill_rounded_ns` 1.278 ms/frame (profiled) vs probe `row` 1.248 ms;
hello `fill_rect_ns` 0.728 ms vs probe `row` 0.785 ms; hello
`sdf_calls` 4,945/frame (all fills) vs probe `sdf_px` 3,982 (rounded
only, the rest are stroke). Counts agree.

## Findings

1. **The background fill is already 100% direct stores.** Every hello
   `fill_rect` row is a full interior row: `fill_row_opaque` writes the
   packed colour directly, no per-pixel coverage work, no `blend_at`.
   Its 0.785 ms/frame probe `row` (resid only — no blend, no SDF) is
   loop/index overhead on 480k stores. Any bulk-row-write win would
   have to come from codegen, not from removing coverage work.
2. **`fill_rounded`'s SDF pixels are mostly constant-coverage runs.**
   2,742 of 3,982 hello SDF px (68.9%) sit in the run quadrant, where
   one `sqrt_approx(qy*qy)` evaluation serves the whole run. Of the
   2,095 cov == 1.0 SDF px, 963 are run pixels and 143 interior
   pixels; the rest (989) are diag/lr pixels that need the per-pixel
   SDF. The probe's `sdf_ns` (0.471 ms/frame) includes two clock
   calls per pixel, so the true Newton cost is below it; the blend
   (0.277 ms) and resid (0.500 ms) are at least as large, so a run
   cache must also collapse the per-pixel blend loop, not just the
   sqrt.
3. **list's `fill_rounded` is negligible** (60.7 SDF px/frame, 0.023
   ms probe row). Any win here is hello-only; `fill_rect`'s interior
   is 98.7% of list fill px, so the background question dominates
   list.
4. **Iteration plan (at most two, per the task timebox):**
   (1) top/bottom straight-edge constant-coverage runs in
   `fill_rounded`, mirroring `stroke_run_cov`/`stroke_run_cov_profiled`
   — one SDF evaluation per run, opaque cov == 1.0 runs written with
   `fill_row_opaque`, other runs blended per pixel with the cached
   coverage. (2) If iteration 1 does not show a clean unprofiled
   interleaved A/B win, try a bulk row write for `fill_row_opaque`
   only (no `memset`: it fills single bytes, not a u32 pattern);
   otherwise revert both and document the no-go here.

## Guardrails

- Pixels must not change: unit 14/14, integration 28/28, all 6 golden
  snapshots 0 differing pixels. Build/test only via `./scripts/nax.sh`.
- `CPUI_FILL_PROBE` stays env-gated and default-off; `CPUI_PAINT_PROFILE`
  counters must stay sane (opaque direct-writes via runs count in
  `opaque_pixels`, not `opaque_calls`).
- Scope: `core/frame.n` fill paths only. No changes to
  `stroke_rounded`'s band cache, `blend_at`, text, glyph cache,
  damage, parallel dispatch, or PNG encode.
- Corner radii, 1px/2px, sub-pixel rects, clipped rects: run
  boundaries must be found by scanning with the same qx/qy tests as
  the generic loop (never algebraic inversion), so radius clamping
  and sub-pixel rects cannot shift a pixel across a boundary.
