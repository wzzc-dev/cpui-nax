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

## Design (implemented, then reverted — see outcome below)

A per-`stroke_rounded`-call memo of `sqrt_approx(qx * qx)` keyed by
the exact f32 `qx`, populated only on the generic sqrt branch when
`qx > 0 && qy <= 0` (left/right straight edges). The memo stores the
`len` value, never a substitute: a hit returns the value the generic
path computed for the identical f32 input, so output is byte-identical
by construction. Top/bottom runs from iteration 1, corner pixels, and
the saturated/no-sqrt branches were untouched. Invalidation: the table
was a fresh local of one `stroke_rounded` call, so entries never
survived into a different call (different `rect`, `corners`, or
`width`); within a call the stored `len` does not depend on `rad` or
`width`, only on `qx`. Capacity was capped (16 slots): pixels farther
than 16 from the outer edge simply missed (fall through to the
generic sqrt) — the memo could only help, never change a result.

Iteration 1 of the implementation indexed the memo by `x - ix0`
(left edge only). Iteration 2 added a second table indexed by
distance from the right edge (`ix1 - 1 - x`), with the side radius
selected by `x * 2 >= ix0 + ix1 - 1` (the same `px >= cx` test the
generic loop uses, in integer form) and the exact-key check guarding
the half switch at `py >= cy` where `rad_l`/`rad_r` change.

## Outcome: NO-GO (both iterations reverted)

Unprofiled interleaved A/B, 6 pairs per side (before = `6d2ee25`,
after = each iteration; same harness, `CPUI_PAINT_PROFILE` unset).
Raw logs in `benchmarks/strokeband2/raw/`. Medians pool all 6 runs
per side.

### Iteration 1 — left-edge memo only

| Scene | Before median | After median | Delta | Pairs won |
|---|---|---:|---:|---:|
| hello (`hello --frames 200 --warmup 20`) | 3.242 ms | 3.242 ms | 0.000 ms (0.0%) | 3/6 |
| list (`list --frames 120 --warmup 20`) | 5.883 ms | 5.521 ms | −0.361 ms (−6.1%) | 5/6 |
| list_static (control) | 5.807 ms | 5.546 ms | −0.261 ms (−4.5%) | 6/6 |

The list numbers look like a win, but they do not reproduce under
scrutiny: the probe's `sqrt_ns` only fell 0.304 → 0.246 ms for
list (a −0.058 ms budget), far below the claimed −0.361 ms, and a
3-pair re-check of the same build gave list −0.645 ms (−10.6%) while
hello went the other way (+0.086 ms, +2.7%). The gain exceeds the
entire sqrt budget the probe measures, so it cannot be sqrt removal;
it is codegen/host luck, not a mechanism.

### Iteration 2 — left + right edge memos

| Scene | Before median | After median | Delta | Pairs won |
|---|---|---:|---:|---:|
| hello (`hello --frames 200 --warmup 20`) | 3.179 ms | 3.221 ms | +0.043 ms (+1.3%) | 3/6 |
| list (`list --frames 120 --warmup 20`) | 5.838 ms | 5.811 ms | −0.027 ms (−0.5%) | 4/6 |
| list_static (control) | 5.811 ms | 5.717 ms | −0.094 ms (−1.6%) | 3/6 |

A strict superset of iteration 1's memo hits (both edges instead of
one) shows no win at all — the extra table/branch codegen cost eats
the sqrt saving. Probe `sqrt_ns` did fall (list 0.317 → 0.171 ms,
hello 0.098 → 0.072 ms), but the unprofiled frame time did not move:
the remaining left/right cost is mostly the per-pixel `blend_at`
loop and coverage arithmetic (resid 0.80 ms hello / 4.06 ms list),
not the Newton iteration. `sqrt_approx` of a square is only ~8
multiply-adds; the memo lookup, branch, and table access cost about
as much as the work they replace.

## Conclusion

Both iterations failed the clean-win bar, so all code changes were
reverted (`core/frame.n` is byte-identical to `6d2ee25`; only this
README and the raw A/B logs were added). The probe numbers above are
the documented no-go: the left/right straight-edge sqrt is already
small after iteration 1, and memoizing it does not move the frame.
Revisit only if a future change makes the band loop itself cheaper
(e.g. a constant-coverage run for the left/right edges, which would
skip the per-pixel `blend_at` dispatch, not just the sqrt).

## Edge cases checked during the (reverted) implementation

- **Corner radii:** the memo only engages on the generic sqrt branch
  with `qx > 0 && qy <= 0` (exactly one component positive), so
  corner diagonals (`qx > 0 && qy > 0`) never touch it. The
  left/right tables are separate because `rad_l` vs `rad_r` differ;
  the exact-key check means a half switch at `py >= cy` can never
  return a value stored under a different side radius.
- **1px / 2px borders:** `width` enters only through the coverage
  formula after `sdf = len - rad`; the memo stores `len` only, which
  is independent of `width`.
- **Sub-pixel rects:** the memo key is the freshly computed f32 `qx`
  from the same `x as f32 + 0.5` / `abs_f(px - cx) - hx + rad`
  sequence as the generic loop, compared with `==`. No algebraic
  inversion, so fractional `rect.x/y/w/h` cannot shift a key.
- **Clipped rects:** the slot index comes from the clipped `outer`
  bounds (`ix0`/`ix1`), and the key is the unclipped `qx`; a pixel
  outside the memo range simply misses.
- **Negative / over-large radii:** radii are clamped to
  `[0, min(hx, hy)]` before the loop, identically in both paths, and
  the memo stores the clamped path's `qx`.
