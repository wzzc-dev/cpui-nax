# Paint-dispatch residual — measurement, no-win (documented)

Base: `main` at `b2403fa` (PR #18 merged). Branch `wzzc-dev/paint-dispatch`.
No code change: this item closes with numbers instead of a forced
optimization. The working tree at `b2403fa` is byte-identical to `main`.

## What the task-stated residual actually was

`benchmarks/paint-decomp/report.md` §1 ranked "paint-dispatch residual"
6th with a ceiling of ~1.02 ms hello, defined as `paint − fill`. That
bound includes `text` (the disjoint partition is `paint = fill + text +
residual`). Re-measured on this host with the existing env-gated
`CPUI_PAINT_PROFILE=1` hooks (`core/prof.x`, default-off), the true
residual is:

| Scene | paint_ns | fill_ns | text_ns | residual (paint − fill − text) |
|---|---:|---:|---:|---:|
| hello | 6.204 ms | 4.846 ms | 1.246 ms | **0.11 ms** |
| list | 11.497 ms | 8.973 ms | 2.006 ms | **0.52 ms** |

Profiled absolutes are overhead-inflated (×~2 vs unprofiled), so these
are *upper bounds* on the dispatch-only cost, not measurements of it.

## Per-site measurement (temporary instrumentation, removed)

`core/prof.x` gained env-gated counters/timers (kinds 22–28) around the
four named sites; `ui/paint.n`, `core/frame.n`, `ui/context.n` and the
bench harness called them. The instrumentation was stashed and dropped
after the runs; nothing here is in the final tree. Profiled per-frame
results (hello 200 frames, list 120 frames):

| Site | hello | list | Exact count |
|---|---:|---:|---|
| `refresh_snapshot` (`ui/context.n` → `ui/offscreen.n`) | 0.000 ms | 0.000 ms | 1.0 / 1.17 calls/frame |
| clip push/pop (`canvas_t.push_clip`/`pop_clip`, incl. `intersect` and the `slice` truncation) | 0.001 ms | 0.004 ms | 1.0 / 7.0 pushes+1.0/7.0 pops per frame |
| per-node prologue (`ui.nodes[idx]` copy + `hidden_v` check + `inherit_text`) | 0.005 ms | 0.040 ms | 10.0 / 87.5 node visits/frame |
| `paint_box_layers` (shadow/bg/gradient/border/ring dispatch) | 0.001 ms | 7.83 ms * | — |
| background `fill_rect`/`clear_rect` (inside `paint_ns`, already in `fill_ns`) | 0.94 ms | 1.05 ms | 1.0 calls/frame |

\* `paint_box_layers` encloses the fill functions it calls, so this is
not dispatch overhead — it is the (already measured) `fill_rounded` /
`stroke_rounded` work inside the box-layer dispatch, counted twice if
summed with `fill_ns`. The dispatch itself (the `has_bg`/`has_border`/
`has_ring` branch chain) is the unclocked remainder and is bounded by
the same 0.001–0.04 ms prologue figure.

`cv.clear()` (`canvas_t.clear`, `core/frame.n`) is `self.clips = []` —
no pixel work — and runs once per frame, inside the `paint_ns` window
but outside every sub-timer; it is at most the ~0.001 ms clip figure.

**Conclusion:** the only named sites that could be optimized in scope
(clip push/pop, `refresh_snapshot`, per-node traversal) total **≤ 0.01 ms
hello / ≤ 0.05 ms list** on this host — about 0.3–0.9% of the frame.
There is no dispatch cost left to remove. The apparent ~1.02 ms in the
decomposition report was `text` (1.25 ms profiled) minus the
over-subtraction noted in that report's §1 overlap warning, not
traversal/clip/snapshot work.

## Candidate tried and reverted: `text_fit` quadratic loop

While isolating the residual, `ui/paint.n`'s per-line truncation block
clocked ~1.0 ms (hello) / ~1.25 ms (list) profiled, but that timer
encloses `draw_text_in` (the raster itself), so it was not a dispatch
measurement. Inside it, `core.text_fit` (`core/text.n`) was a genuine
quadratic loop: one byte removed per iteration, re-measuring the whole
prefix plus an `O(n)` `s_sub` rebuild per removal. It was rewritten to a
single forward pass accumulating per-codepoint prefix widths, with a
cut point proven byte-identical to the old loop (continuation-byte
removals cannot change the measured width, so the stop point is always
a codepoint boundary; prefix sums are forward sums, bit-identical to
re-measurement). `core/text.n` was therefore touched, outside the
task's stated scope (`ui/paint.n`, `ui/context.n`, `ui/ui.n`,
`core/frame.n` helpers), and it did not move the needle:

- Interleaved A/B, unprofiled, 6 pairs (before/after, pooled medians):
  hello 3291.8 µs → 3290.0 µs (−0.1%); list 5613.5 µs → 5737.4 µs
  (+2.2%, i.e. no improvement).
- Profiled `paint_ns`/`text_lookup_ns` were unchanged before/after
  (hello 5.965 → 6.180 ms, list 10.253 → 10.487 ms — both within run
  noise and in the wrong direction).

Reason: in hello/list the `truncate` flag is set on almost no painted
lines (buttons use `truncate=false`, long text goes through
`text_wrap`, not `text_fit`), so the quadratic loop is cold in these
scenes. The change was reverted (`git checkout -- core/text.n`) rather
than kept as an unmeasured micro-optimization outside scope.

## Before / after (unprofiled, this host)

No change was kept, so "before" and "after" are the same code at
`b2403fa`. Unprofiled medians, 3 runs each, this host
(Intel Xeon Gold 5218 class, Nax v0.7.4 via `scripts/nax.sh`):

| Scene | Median (3 runs) | Runs |
|---|---:|---|
| hello (`hello --frames 200 --warmup 20`) | 3194.5 µs | 3247.8 / 3116.7 / 3194.5 |
| list (`list --frames 120 --warmup 20`) | 5637.4 µs | 5876.8 / 5586.7 / 5637.4 |
| hello_static (paint skipped) | 283.5 µs | 245.5 / 283.5 / 298.1 |
| list_static (scroll damages viewport; still paints damaged rows) | 5838.2 µs | 5872.5 / 5582.9 / 5838.2 |

The `list_static` figure matches the decomposition report's note that
`target.dirty = false` still damages the viewport on scroll, so it is
not a paint-free control (the true paint-free variant needs
`CPUI_PAINT_PROFILE=1 CPUI_PAINT_SKIP=1`, which was not needed here
since no change was made).

## Verification

No code changed, so the guardrails were verified on the untouched tree:

- `timeout 180 ./scripts/nax.sh test tests/tests.n` — All 14 passed.
- `timeout 240 ./scripts/nax.sh test tests/integration/integration.n` — All 28 passed.
- `timeout 540 ./scripts/snapshot.sh` — 6/6, 0 differing pixels each.
- `CPUI_PAINT_PROFILE=1`: counters sane, `paint_ns` unchanged (same
  code); no hook added or removed in the final tree.

## Clip / snapshot edge cases checked

None changed: no clip push/pop, `refresh_snapshot`, or dispatch code
was modified, so there is no stale-clip or stale-snapshot risk to
prove. The measurements above (1 clip pair/frame in hello, 7 in list;
1 snapshot/frame) confirm the sites are exercised by the bench scenes
but cost nothing measurable.
