# blend_at /255 lookup table

Base: `main` at `cd68aa8` (PR #15 merged). Change: `core/frame.n` only.
`canvas_t.blend_at` used to compute five integer divisions per partial
pixel, all of the form `(v * m + 127) / 255` with `v, m` in `[0, 255]`
(`cov_a`, plus one source and one destination term per RGBA channel).
The Nax compiler does not strength-reduce integer division
(`benchmarks/codegen/report.md`), so the divisions are removed with a
table instead of by hoping codegen helps.

## The table

`blend_div255_table[(v << 8) | m] = (v * m + 127) / 255` for every
`v, m` in `[0, 255]` — 65,536 `u8` entries, 64 KiB. It is built lazily
on the first `blend_at` call, once per process, by
`blend_div255_init()`; a single `blend_div255_ready` flag guards the
build, and the first-call cost is absorbed by bench warmup. Every
index is in range by construction: `cov_i`, colour alpha, channel bytes
and `keep = 255 - cov_a` are all clamped or derived into `[0, 255]`
before indexing.

### Exactness argument

The table is *defined* as the old formula, entry by entry. It is not an
approximation, a reciprocal, or a fitted polynomial: for each of the
65,536 possible `(v, m)` pairs the stored byte is literally the result
of the expression the old code evaluated. Therefore every lookup returns
the same integer the division returned, for every coverage/alpha
combination, and no rounding edge case can differ. The two shortcuts
used around the table are identities over the whole input range:

- Colour alpha 255: `(cov_i * 255 + 127) / 255 == cov_i` for all
  `cov_i` in `[0, 255]`, because the dividend is `255 * cov_i + 127`
  with `0 <= 127 < 255`. The `cov_a` lookup is skipped.
- `cov_a == 255` (`keep == 0`): `(v * 255 + 127) / 255 == v` and
  `(dst * 0 + 127) / 255 == 0` for all `v, dst` in `[0, 255]`, so the
  output is exactly the source colour. The four channel lookups are
  skipped.

Verified exhaustively before trusting the table: a throwaway program
(not committed as a test, so suite counts are unchanged) compared
`blend_at` against a verbatim copy of the pre-LUT implementation over
24 coverage values (including 0, negative, > 1, and the `cov * 255 +
0.5` rounding boundaries), 8 alphas, 8^3 channel bytes and 7
destination bytes — 72,704 blends, 0 mismatches — plus the two shortcut
identities over all 256 values. `parallel.x:par_blend` was left
unchanged: it mirrors the old formula, which still matches the LUT
bit-for-bit, and parallel dispatch is out of scope.

## Verification

- Unit tests: `timeout 180 ./scripts/nax.sh test tests/tests.n` —
  **All 14 passed**.
- Integration: `timeout 240 ./scripts/nax.sh test
  tests/integration/integration.n` — **All 28 passed**.
- Snapshots: `timeout 540 ./scripts/snapshot.sh` — **6 passed, 0
  failed**, 0 differing pixels and max channel delta 0 on every golden
  (hello, gallery, catalog, list, canvas, theme).
- `CPUI_PAINT_PROFILE=1`: counters identical before/after (hello:
  blend_calls 3,756,600, edge_calls 1,772,600, opaque_calls 1,984,000;
  list: 2,634,575 / 1,191,010 / 1,443,565), while per-frame `edge_ns`
  fell 1.409 -> 0.734 ms (hello) and 1.264 -> 0.832 ms (list) and
  `text_blend_ns` 1.608 -> 1.076 ms (hello). Profiled absolutes are
  overhead-inflated; only the before/after comparison matters.

## Before / after (unprofiled)

Host: Intel Xeon Gold 5218 @ 2.30 GHz, 32 vCPU, KVM, Nax v0.7.4 via
`scripts/nax.sh`. `benchmarks/bench/bench.n` built once per side from
`cd68aa8` (before) and from this branch (after); same binary
invocations, `CPUI_PAINT_PROFILE` unset. Three separate runs per side,
then six interleaved A/B pairs (before, after, before, after, …) to
cancel host drift: the after binary was faster in all 12 paired
comparisons. The medians below pool all 9 runs per side (3 + 6).

| Scene | Before median | After median | Delta |
|---|---:|---:|---:|
| hello (`hello --frames 200 --warmup 20`) | 4.011 ms | 3.542 ms | **−0.470 ms (−11.7%)** |
| list (`list --frames 120 --warmup 20`) | 7.209 ms | 6.537 ms | **−0.672 ms (−9.3%)** |
| hello_static (paint skipped) | 0.393 ms | 0.508 ms | within batch drift (see note) |

Per-run medians (ms):

| Run | hello before | hello after | list before | list after |
|---:|---:|---:|---:|---:|
| 1 | 4.161 | 3.718 | 7.325 | 6.510 |
| 2 | 3.288 | 3.533 | 6.097 | 6.500 |
| 3 | 3.580 | 3.731 | 6.887 | 6.560 |
| A/B 1 | 4.016 | 3.542 | 7.224 | 6.743 |
| A/B 2 | 4.011 | 3.786 | 7.769 | 6.617 |
| A/B 3 | 3.858 | 3.524 | 7.313 | 6.465 |
| A/B 4 | 4.023 | 3.482 | 7.047 | 6.889 |
| A/B 5 | 3.934 | 3.526 | 7.054 | 6.249 |
| A/B 6 | 4.178 | 3.651 | 7.209 | 6.537 |

The static control moved between the two initial batches (+29% for
hello_static, −9% for list_static) even though static frames skip
painting entirely — i.e. this host drifts by tens of percent between
batches, which is why the interleaved A/B pairs (after wins 12/12) are
the reliable evidence, and the pooled medians above are reported
alongside them rather than as the sole claim. Means agree with the
medians: hello 3.894 -> 3.610 ms (−7.3%), list 7.103 -> 6.563 ms
(−7.6%).

## What did not change

The opaque fast path (`coverage >= 1.0 && a == 255` direct store) and
`fill_row_opaque` are untouched. Stroke geometry, SDF, text shaping,
glyph cache, damage logic and parallel dispatch are untouched. The
profiler hooks keep their positions and stay env-gated and default-off.
