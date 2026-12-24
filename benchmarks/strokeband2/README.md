# stroke_rounded left/right straight-edge run cache — probe measurement (iteration 2)

Base: `main` at `6d2ee25` (PR #21 merged). This is checkpoint 1 of the
iteration-2 investigation: measure where the sqrt pixels left by the
iteration-1 top/bottom run cache spend their time *before* changing the
algorithm. No production behaviour change: the probe is the existing
env-gated `CPUI_STROKE_PROBE=1` hook (`core/prof.x` + `core/frame.n`,
default off), run on a bench binary built from `6d2ee25`.

## Probe setup

`CPUI_STROKE_PROBE=1 /tmp/bench-before hello --frames 200 --warmup 20`
and `list --frames 120 --warmup 20`. Counts per frame; timers are
per-frame ms of the probe-instrumented loop (inflated by the probe's
own clock calls, so read as shares). `sqrt_straight_px` after iteration
1 is exactly the left/right straight-edge set: top/bottom straight
runs are already cached by `stroke_run_cov`, so the remaining
`sqrt_straight` pixels all take the generic `stroke_band_pixel` sqrt
branch with `qy <= 0` and `qx > 0`.

| Per frame | hello | list |
|---|---:|---:|
| stroke calls / rows | 3 / 85 | 1.17 / 269.5 |
| interior_px | 12,140 | 211,703.3 |
| band_px | 12,773 | 20,066.7 |
| sat_px | 2,360 | 3,971.3 |
| nosat_px | 0 | 0 |
| sqrt_px (corner / straight) | 998 (393 / 605) | 3,249.2 (182 / 3,067.2) |
| cov0_px | 1,759 | 2,559.7 |
| blend_px (cov 1.0 / < 1.0) | 8,654 (7,092 / 1,562) | 13,535.7 (11,517.3 / 2,018.3) |
| row_ns | 1.553 | 5.514 |
| sqrt_ns | 0.098 | 0.317 |
| blend_ns | 0.557 | 0.834 |
| resid_ns | 0.897 | 4.364 |

## Findings

1. **The remaining sqrt pixels are left/right straight edges, and the
   sqrt timer is now small.** Iteration 1 cut `sqrt_px` per frame from
   10,413 (hello) / 16,095 (list) to 998 / 3,249. The residue is
   605 / 3,067 straight-edge pixels (the left/right edges) plus the
   irreducible corner diagonals (393 / 182). The probe's `sqrt_ns`
   (which includes 2 clock calls per sqrt pixel) is only 0.098 ms
   (hello) / 0.317 ms (list) per frame — at most ~6% / ~6% of the
   probe's row time, and the true Newton cost is below that because
   `prof_probe_start`/`prof_probe_accum` clock calls dominate the
   measurement. Memoizing the sqrt can therefore save at most a few
   hundredths of a ms per frame on these scenes unless the memo lookup
   itself replaces other per-pixel work.
2. **The residual is not the sqrt.** `resid = row - sqrt - blend` is
   0.897 ms (hello) / 4.364 ms (list) per frame — the per-pixel
   `blend_at` loop, `dx`/`abs_f` recomputation, coverage arithmetic,
   and probe bookkeeping. List's residual is dominated by the
   211,703 interior direct-writes and 13,536 band blends per frame,
   not the 3,067 remaining sqrt pixels. Any win here must come from
   skipping per-pixel work, not just the Newton iteration.
3. **Left/right `len` depends only on `qx`.** In the generic sqrt
   branch (`core/frame.n:610-618`), when `qx > 0 && qy <= 0`, `my`
   clamps to 0 and `m` clamps to 0, so `len = sqrt_approx(qx * qx)`
   and `sdf = len - rad` — independent of `qy`. The memo key is the
   exact f32 `qx` value (Nax has no f32 bitcast; `as u32` truncates),
   so a hit compares the stored f32 with `==` against the freshly
   computed f32. The same `qx` recurs on every row of a call (and on
   rows of a half with the same side radius), so the memo hit rate
   should be high for tall rects.

## Design (iteration 2, to implement next)

A per-`stroke_rounded`-call memo of `sqrt_approx(qx * qx)` keyed by
the exact f32 `qx`, populated only on the generic sqrt branch when
`qx > 0 && qy <= 0` (left/right straight edges). The memo stores the
`len` value, never a substitute: a hit returns the value the generic
path computed for the identical f32 input, so output is byte-identical
by construction. Top/bottom runs from iteration 1, corner pixels, and
the saturated/no-sqrt branches are untouched. Invalidation: the table
is a fresh local array at the top of each `stroke_rounded` call, so
entries never survive into a different call (different `rect`,
`corners`, or `width`); within a call the stored `len` does not
depend on `rad`/`width`, only on `qx`. Capacity is capped: a small
fixed table with linear search, and once full, new distinct `qx`
values simply miss (fall through to the generic sqrt) — the memo can
only help, never change a result.

If the measured unprofiled win is not clean (interleaved A/B, ≥3
runs), revert all code changes and keep this measurement as the
documented no-go.
