# stroke_rounded fast path — before / after

Branch: `wzzc-dev/stroke-fastpath`, base `acac022` (main, PR #14 merged).
Change: `core/frame.n` only — hoisted SDF constants out of the per-pixel
loop, per-row `dy`/radii precomputation, direct write for pixels whose
SDF provably saturates both coverage factors, and the Newton-sqrt branch
kept verbatim for the diagonal corner zones. No pixel changes.

Method: `benchmarks/bench/bench.n` built via `scripts/build.sh`,
UNPROFILED (`CPUI_PAINT_PROFILE` unset), same harness before and after,
3 runs each; each run reports the median of its own frame samples.
`hello` = 200 frames / 20 warmup; `list` = 120 frames / 20 warmup.
`list_static` (bench's paint-skip variant) repaints damaged rows only,
so it is a weak proxy for stroke cost — included for completeness.

| Scene | Before (ms) | After (ms) | Median-of-medians |
|---|---|---|---|
| hello_full | 4.7138 / 4.4122 / 4.6916 | 3.9026 / 4.2072 / 4.2509 | 4.6916 -> 4.2072 (-10.3%) |
| hello_static | 0.4813 / 0.4637 / 0.5080 | 0.3988 / 0.4631 / 0.4982 | 0.4813 -> 0.4631 (-3.8%) |
| list_scroll | 7.5323 / 6.8997 / 7.4821 | 6.9443 / 6.5416 / 6.9941 | 7.4821 -> 6.9443 (-7.2%) |
| list_static | 7.8290 / 7.6010 / 7.6691 | 7.2263 / 7.0966 / 7.2912 | 7.6691 -> 7.2263 (-5.8%) |

Notes:

- The gain is real but modest, below the corrected `stroke_rounded`
  share in `benchmarks/paint-decomp/report.md` (65-70% of frame):
  most remaining stroke cost is `blend_at` for the ~2px border band
  itself (every band pixel still needs a blend, and non-opaque colors
  still go through `blend_at`), plus `sqrt_approx` in the corner
  diagonal zones. The hoisted constants and saturated-pixel direct
  writes remove only the SDF setup and the interior `blend_at` calls.
- `hello_static` moves only by noise (it skips painting entirely);
  the hello/list improvements track stroke cost, not the static path.
- Pixel exactness: unit 14/14, integration 28/28, `scripts/snapshot.sh`
  6/6 with 0 differing pixels and max channel delta 0.
