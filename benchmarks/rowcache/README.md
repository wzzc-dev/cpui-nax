# Row-level paint cache — no-go

A row-level paint cache for virtual list / table rows was investigated
and **not merged**: the cache can be made pixel-exact, but only under
gates that reject every row in the benchmark scene, and the attempt to
cache transparent rows regressed the benchmark by 8x. This document
records what was measured and why, so the idea is not retried in the
same shape.

## What was built

Cache keyed by the row's recursive `node_paint_key`, physical size,
frame scale, theme fingerprint and a generation bumped on
theme/appearance/zoom/text-scale changes; whole table dropped on
target resize. On a miss the row was painted into a whole-frame
scratch `canvas_t` at natural coordinates and its physical rect copied
into the destination; on a hit the cached bitmap was blitted. Rows
were rejected when their subtree contained CANVAS/CUSTOM/SPINNER
nodes, paint callbacks, partial-alpha paint colors, or a focus ring
within reach (rings spill up to 4 px past their node rect).

Pixel exactness was achieved in two stages:

1. **Destination seeding.** The scratch rect is seeded from the
   destination's current pixels, not `theme.background`. Rows paint
   over a bordered container's `stroke_rounded`, whose interior
   coverage saturates to a solid `theme.border` fill; seeding from
   white produced 47% differing pixels on the first frame.
2. **Opaque row background gate.** Without an opaque, square-cornered
   row background, descendant pixels (text anti-aliasing above all)
   blend over whatever the destination held at capture time. The
   seeded capture is only reproducible when the row covers its own
   rect opaquely. With this gate the first frame and a full
   `--simulate` run of `examples/list` are both **0 differing pixels**
   against a baseline render.

## Why it does not pay off

### The benchmark rows are never cacheable

The bench list (`benchmarks/bench/bench.n`, `bench_list`) renders
rows that are transparent BOX nodes containing a single ghost button
(`list_build` in `ui/data.n` sets no row background). The opaque
row-background gate rejects every one of them, so the cache never
engages in the benchmark. Measured unprofiled, 200 frames / 20
warmup, three runs:

| scene | baseline (main) | gated cache | change |
|---|---|---|---|
| list_scroll median us | 6613.8, 6695.4, 6770.5 | 6776.9, 7039.5, 6880.0 | +1 to +5% (overhead only) |
| list_static median us | 7055.2, 6767.5, 6795.6 | 6874.8, 6736.4, 7018.7 | neutral |
| hello_full median us | 3987.6 | 3593.6 | control, noise-level |

The cache only engages for rows with an opaque background, e.g.
hovered table rows (`theme.muted`). Those are not the scroll path.

### Relaxing the gate regresses badly

Two relaxation attempts were measured:

- **Clip in the key.** Including the current clip in the key
  (plus ancestor paint keys) made the capture deterministic, and
  `--simulate` was again 0 diffs. But `paint_tree` is called once
  per dirty rect (~20 times per scroll frame), so every pass sees
  a different clip and misses, repainting the row into the scratch
  canvas. Unprofiled medians: **list_scroll 53183.9, 56191.7,
  56609.6 us** and **list_static 54135.1, 55100.2, 57329.2 us** —
  roughly 8x slower than baseline.

- **Fractional alignment gate.** Rows are fractional (y = 131.52,
  107.52, ...), and a fractional row shares its edge pixel row with
  a sibling whose paint order determines the seed. Rejecting
  fractional rows made the cache inert in the bench; allowing them
  reintroduced diffs (2223 differing pixels on `--simulate`).

The root problem is structural: partial repaint calls `paint_tree`
once per dirty rect, so any per-pass capture cost is multiplied by
the number of dirty rects, and the destination under a row is not a
function of the row alone (it depends on which dirty rects were
painted before it).

## What would be needed to retry

- Paint rows once per frame (single `paint_tree` per frame with a
  union clip), or cache at a level above the dirty-rect loop.
- A capture method that does not depend on the destination seed:
  e.g. two-pass capture (paint over two different seeds, solve for
  effective source alpha) — costlier than the paint it saves for a
  single text row.
- A bench scene whose rows have opaque backgrounds (table rows),
  since the current list bench cannot exercise any opaque-gate
  cache.

No changes were merged. `ui/paint.n`, `ui/ui.n` and `ui/context.n`
are untouched relative to `main`.
