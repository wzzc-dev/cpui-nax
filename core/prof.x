// Painting-cost decomposition profiler (measurement only, off by default).
//
// Activated only when the environment variable CPUI_PAINT_PROFILE=1 is
// set. When disabled, every function below is a single predictable branch
// with no state, no clock call, and no allocation, and the counters in
// core/frame.n, core/font_ft.x, core/text.n, core/image.n and
// ui/context.n change nothing about pixels, order, or control flow.
//
// All timers use CLOCK_MONOTONIC via libc.clock_gettime. Costs are
// accumulated as integer nanoseconds and pixel counts, then divided by
// the number of profiled frames when reported, so the numbers are
// directly comparable with the hello / hello_static / list benches.
//
// This file is .x (no GC) like font_ft.x: the hot-path hooks only touch
// plain globals and never allocate.
//
// Categories (frame_t.text_ft):
//   text_ns        whole frame_t.text_ft call
//   text_lookup_ns ft_glyph calls only (cache scan + FT raster on miss)
//   text_blend_ns  glyph-ink alpha-blend loop only (per-pixel blend_at)
//   text_other_ns  text_ns - text_lookup_ns - text_blend_ns (decode, setup)
//   text_measure_ns text measurement (text_measure / glyph_advance paths)
//   text_ft_calls  number of text_ft invocations
//   ft_cache_hits  ft_glyph cache hits
//   ft_cache_misses ft_glyph cache misses (each renders a glyph)
//   ft_lookup_ns   ft_glyph total time (hit path + miss path)
//   ft_render_ns   ft_render time (miss path only, FT raster + copy)
//
// Categories (canvas fills):
//   opaque_ns        fill_row_opaque / direct-write interior pixels
//   edge_ns          blend_at calls with coverage < 1.0 and colour.a == 255
//   partial_ns       blend_at calls with colour.a < 255 (any coverage)
//   sdf_ns           rounded_sdf_fast time (rounded fills / strokes)
//   fill_ns          fill_rect + fill_rounded + fill_gradient + stroke_rounded
//   fill_rect_ns     canvas_t.fill_rect only
//   fill_rounded_ns  canvas_t.fill_rounded only
//   fill_gradient_ns canvas_t.fill_gradient only
//   stroke_ns        canvas_t.stroke_rounded only
//   blend_calls      total blend_at invocations
//   edge_calls       blend_at with coverage < 1.0 and colour.a == 255
//   partial_calls    blend_at with colour.a < 255
//   opaque_calls     blend_at with coverage >= 1.0 and colour.a == 255
//   opaque_pixels    pixels written by fill_row_opaque / direct writes
//   sdf_calls        rounded_sdf_fast invocations
//
// Categories (other drawing):
//   line_ns       canvas_t.line time
//   circle_ns     canvas_t.circle time
//   fill_path_ns  canvas_t.fill_path + fill_path_gradient time
//   draw_image_ns canvas_t.draw_image time
//
// Categories (frame pipeline, ui/context.n):
//   prepaint_ns   build + layout + damage (everything before paint dispatch)
//   paint_ns      paint dispatch (fill_rect background + paint_tree calls)
//   damage_ns     ctx_dirty_compact only (damage union / overlap subtraction)

import libc

// The report is emitted by the .n bench harness (prof_report_text), not
// from .x: variadic libc.printf is not supported on linux_amd64 and
// .n printf is not callable from .x.

var prof_enabled_v = false
var prof_enabled_checked = false

var text_ns = 0 as i64
var text_lookup_ns = 0 as i64
var text_blend_ns = 0 as i64
var text_measure_ns = 0 as i64
var ft_cache_hits = 0 as i64
var ft_cache_misses = 0 as i64
var ft_lookup_ns = 0 as i64
var ft_render_ns = 0 as i64
var text_ft_calls = 0 as i64
var opaque_ns = 0 as i64
var edge_ns = 0 as i64
var partial_ns = 0 as i64
var sdf_ns = 0 as i64
var fill_ns = 0 as i64
var fill_rect_ns = 0 as i64
var fill_rounded_ns = 0 as i64
var fill_gradient_ns = 0 as i64
var stroke_ns = 0 as i64
var line_ns = 0 as i64
var circle_ns = 0 as i64
var fill_path_ns = 0 as i64
var draw_image_ns = 0 as i64
var prepaint_ns = 0 as i64
var paint_ns = 0 as i64
var damage_ns = 0 as i64
var blend_calls = 0 as i64
var edge_calls = 0 as i64
var partial_calls = 0 as i64
var opaque_calls = 0 as i64
var opaque_pixels = 0 as i64
var sdf_calls = 0 as i64

fn prof_now_ns():i64 {
    var ts = libc.timespec{}
    libc.clock_gettime(libc.CLOCK_MONOTONIC, &ts)
    return ts.tv_sec * 1000000000 + ts.tv_nsec
}

// Resolves the enable flag once from CPUI_PAINT_PROFILE. A value of "1"
// enables profiling; anything else (including unset) leaves it off.
pub fn prof_enabled():bool {
    if prof_enabled_checked { return prof_enabled_v }
    prof_enabled_checked = true
    var v = libc.getenv('CPUI_PAINT_PROFILE'.to_cstr())
    if v != null {
        var s = v.to_string()
        if s.len() > 0 && s[0] == 49 {
            prof_enabled_v = true
        }
    }
    return prof_enabled_v
}

pub fn prof_start():i64 {
    if !prof_enabled() { return 0 }
    return prof_now_ns()
}

pub fn prof_stop(int kind, i64 t0) {
    if t0 == 0 { return }
    var dt = prof_now_ns() - t0
    if kind == 0 { text_ns += dt }
    if kind == 1 { text_lookup_ns += dt }
    if kind == 2 { text_blend_ns += dt }
    if kind == 3 { text_measure_ns += dt }
    if kind == 4 { ft_lookup_ns += dt }
    if kind == 5 { ft_render_ns += dt }
    if kind == 6 { opaque_ns += dt }
    if kind == 7 { edge_ns += dt }
    if kind == 8 { partial_ns += dt }
    if kind == 9 { sdf_ns += dt }
    if kind == 10 { fill_ns += dt }
    if kind == 11 { fill_rect_ns += dt }
    if kind == 12 { fill_rounded_ns += dt }
    if kind == 13 { fill_gradient_ns += dt }
    if kind == 14 { stroke_ns += dt }
    if kind == 15 { line_ns += dt }
    if kind == 16 { circle_ns += dt }
    if kind == 17 { fill_path_ns += dt }
    if kind == 18 { draw_image_ns += dt }
    if kind == 19 { prepaint_ns += dt }
    if kind == 20 { paint_ns += dt }
    if kind == 21 { damage_ns += dt }
}

pub fn prof_hit() {
    if !prof_enabled() { return }
    ft_cache_hits += 1
}

pub fn prof_miss() {
    if !prof_enabled() { return }
    ft_cache_misses += 1
}

pub fn prof_text_call() {
    if !prof_enabled() { return }
    text_ft_calls += 1
}

pub fn prof_blend(f32 coverage, int a) {
    if !prof_enabled() { return }
    blend_calls += 1
    if a < 255 {
        partial_calls += 1
    } else if coverage < 1.0 {
        edge_calls += 1
    } else {
        opaque_calls += 1
    }
}

pub fn prof_opaque_pixels(int n) {
    if !prof_enabled() { return }
    opaque_pixels += n
}

pub fn prof_sdf_call() {
    if !prof_enabled() { return }
    sdf_calls += 1
}

// ---------------------------------------------------------------------------
// stroke_rounded band probe (measurement only, off by default).
//
// Activated only when CPUI_STROKE_PROBE=1. Separates stroke_rounded's
// interior direct-writes from edge-band work, which the aggregate
// opaque/edge/SDF counters cannot: band pixels by outcome (saturated
// direct-write, no-sqrt arithmetic, sqrt branch split into true corner
// diagonals vs one-component straight edges), coverage-zero discards,
// and blend_at calls by coverage >= 1 vs < 1. Timers: whole row x-loop
// (probe_row_ns), the sqrt branch body (probe_sqrt_ns), and the band
// blend_at call (probe_blend_ns, includes ~2 clock calls per blend).
// probe_row_ns - probe_sqrt_ns - probe_blend_ns bounds the remaining
// per-pixel coverage arithmetic. Counts are exact; timers are inflated
// by the probe's own clock calls, so use them for shares, not absolutes.
var probe_enabled_v = false
var probe_enabled_checked = false

var probe_calls = 0 as i64
var probe_rows = 0 as i64
var probe_interior_px = 0 as i64
var probe_band_px = 0 as i64
var probe_sat_px = 0 as i64
var probe_nosat_px = 0 as i64
var probe_sqrt_px = 0 as i64
var probe_sqrt_corner_px = 0 as i64
var probe_sqrt_straight_px = 0 as i64
var probe_cov0_px = 0 as i64
var probe_blend_px = 0 as i64
var probe_blend_cov1_px = 0 as i64
var probe_blend_covlt1_px = 0 as i64
var probe_row_ns = 0 as i64
var probe_sqrt_ns = 0 as i64
var probe_blend_ns = 0 as i64

pub fn prof_stroke_probe():bool {
    if probe_enabled_checked { return probe_enabled_v }
    probe_enabled_checked = true
    var v = libc.getenv('CPUI_STROKE_PROBE'.to_cstr())
    if v != null {
        var s = v.to_string()
        if s.len() > 0 && s[0] == 49 {
            probe_enabled_v = true
        }
    }
    return probe_enabled_v
}

pub fn prof_probe_start():i64 {
    if !prof_stroke_probe() { return 0 }
    return prof_now_ns()
}

pub fn prof_probe_accum(int kind, i64 t0) {
    if t0 == 0 { return }
    var dt = prof_now_ns() - t0
    if kind == 1 { probe_row_ns += dt }
    if kind == 2 { probe_sqrt_ns += dt }
    if kind == 3 { probe_blend_ns += dt }
}

pub fn prof_probe_call() {
    if !prof_stroke_probe() { return }
    probe_calls += 1
}

// Row-local band counts, flushed once per row by stroke_rounded.
pub fn prof_probe_row(int interior, int band, int sat, int nosat, int sqrt_px,
        int sqrt_corner, int sqrt_straight, int cov0, int blend, int blend_cov1,
        int blend_covlt1) {
    if !prof_stroke_probe() { return }
    probe_rows += 1
    probe_interior_px += interior
    probe_band_px += band
    probe_sat_px += sat
    probe_nosat_px += nosat
    probe_sqrt_px += sqrt_px
    probe_sqrt_corner_px += sqrt_corner
    probe_sqrt_straight_px += sqrt_straight
    probe_cov0_px += cov0
    probe_blend_px += blend
    probe_blend_cov1_px += blend_cov1
    probe_blend_covlt1_px += blend_covlt1
}

pub fn prof_probe_reset() {
    if !prof_stroke_probe() { return }
    probe_calls = 0
    probe_rows = 0
    probe_interior_px = 0
    probe_band_px = 0
    probe_sat_px = 0
    probe_nosat_px = 0
    probe_sqrt_px = 0
    probe_sqrt_corner_px = 0
    probe_sqrt_straight_px = 0
    probe_cov0_px = 0
    probe_blend_px = 0
    probe_blend_cov1_px = 0
    probe_blend_covlt1_px = 0
    probe_row_ns = 0
    probe_sqrt_ns = 0
    probe_blend_ns = 0
}

pub fn prof_probe_snapshot(int frames):[i64; 16] {
    [i64; 16] out = []
    out[0] = probe_calls
    out[1] = probe_rows
    out[2] = probe_interior_px
    out[3] = probe_band_px
    out[4] = probe_sat_px
    out[5] = probe_nosat_px
    out[6] = probe_sqrt_px
    out[7] = probe_sqrt_corner_px
    out[8] = probe_sqrt_straight_px
    out[9] = probe_cov0_px
    out[10] = probe_blend_px
    out[11] = probe_blend_cov1_px
    out[12] = probe_blend_covlt1_px
    out[13] = probe_row_ns
    out[14] = probe_sqrt_ns
    out[15] = probe_blend_ns
    return out
}

// ---------------------------------------------------------------------------
// text_ft ink-loop probe (measurement only, off by default).
//
// Activated only when CPUI_INK_PROBE=1. Reports, per frame, whether the
// per-glyph ink loop has run-length structure worth batching: how many
// glyph bitmaps are drawn, how many clip-visible cells are scanned, how
// many are cov == 0 / partial / 255, how many cells are clipped by the
// x clip, and the run-length distribution of consecutive cells sharing
// the same coverage byte within a row (runs break at cov == 0, at a
// coverage change, at a clip cut, and at row ends). Counts are exact;
// the probe path duplicates the ink loop with the same blend calls, so
// pixels are unchanged. Runs are recorded in fixed-length buckets:
// len 1..8, and 9+ (bucket index 8). max_run_len is the longest run
// seen since reset.
var ink_probe_enabled_v = false
var ink_probe_enabled_checked = false

var ink_glyphs = 0 as i64
var ink_visited = 0 as i64
var ink_nonzero = 0 as i64
var ink_cov255 = 0 as i64
var ink_partial = 0 as i64
var ink_cov0 = 0 as i64
var ink_clipped = 0 as i64
var ink_runs = 0 as i64
var ink_max_run_len = 0 as i64
var ink_r1 = 0 as i64
var ink_r2 = 0 as i64
var ink_r3 = 0 as i64
var ink_r4 = 0 as i64
var ink_r5 = 0 as i64
var ink_r6 = 0 as i64
var ink_r7 = 0 as i64
var ink_r8 = 0 as i64
var ink_r9 = 0 as i64

pub fn prof_ink_probe():bool {
    if ink_probe_enabled_checked { return ink_probe_enabled_v }
    ink_probe_enabled_checked = true
    var v = libc.getenv('CPUI_INK_PROBE'.to_cstr())
    if v != null {
        var s = v.to_string()
        if s.len() > 0 && s[0] == 49 { ink_probe_enabled_v = true }
    }
    return ink_probe_enabled_v
}

pub fn prof_ink_flush(int glyphs, int visited, int nonzero, int cov255,
        int partial, int cov0, int clipped, int runs, int max_run_len) {
    if !prof_ink_probe() { return }
    ink_glyphs += glyphs
    ink_visited += visited
    ink_nonzero += nonzero
    ink_cov255 += cov255
    ink_partial += partial
    ink_cov0 += cov0
    ink_clipped += clipped
    ink_runs += runs
    if max_run_len > ink_max_run_len { ink_max_run_len = max_run_len }
}

pub fn prof_ink_flush_runs(int r1, int r2, int r3, int r4, int r5,
        int r6, int r7, int r8, int r9) {
    if !prof_ink_probe() { return }
    ink_r1 += r1
    ink_r2 += r2
    ink_r3 += r3
    ink_r4 += r4
    ink_r5 += r5
    ink_r6 += r6
    ink_r7 += r7
    ink_r8 += r8
    ink_r9 += r9
}

pub fn prof_ink_reset() {
    if !prof_ink_probe() { return }
    ink_glyphs = 0
    ink_visited = 0
    ink_nonzero = 0
    ink_cov255 = 0
    ink_partial = 0
    ink_cov0 = 0
    ink_clipped = 0
    ink_runs = 0
    ink_max_run_len = 0
    ink_r1 = 0
    ink_r2 = 0
    ink_r3 = 0
    ink_r4 = 0
    ink_r5 = 0
    ink_r6 = 0
    ink_r7 = 0
    ink_r8 = 0
    ink_r9 = 0
}

// ---------------------------------------------------------------------------
// glyph-cache chain probe (measurement only, off by default).
//
// Activated only when CPUI_GLYPH_PROBE=1. Records, per ft_cache_find
// lookup: the full bucket-chain length (1..8, 9+), the hit depth
// (0 = head, 1 = second entry, ...), the number of entries compared on a
// miss, and separate timers for the hash computation vs the chain walk.
// The probe path walks the whole chain (the production path stops at the
// first hit), so walk_ns is inflated by the extra tail traversal; chain
// lengths, depths, and step counts are exact. Timers include two clock
// calls per measurement, so use them for shares, not absolutes.
// var glyph_probe_enabled_v = false
var glyph_probe_enabled_v = false
var glyph_probe_enabled_checked = false

var glyph_calls = 0 as i64
var glyph_hits = 0 as i64
var glyph_misses = 0 as i64
var glyph_miss_steps = 0 as i64
var glyph_chain_len_sum = 0 as i64
var glyph_depth_sum = 0 as i64
var glyph_hash_ns = 0 as i64
var glyph_walk_ns = 0 as i64
[i64; 9] glyph_chain_hist = []
[i64; 9] glyph_depth_hist = []

pub fn prof_glyph_probe():bool {
    if glyph_probe_enabled_checked { return glyph_probe_enabled_v }
    glyph_probe_enabled_checked = true
    var v = libc.getenv('CPUI_GLYPH_PROBE'.to_cstr())
    if v != null {
        var s = v.to_string()
        if s.len() > 0 && s[0] == 49 { glyph_probe_enabled_v = true }
    }
    return glyph_probe_enabled_v
}

pub fn prof_glyph_start():i64 {
    if !prof_glyph_probe() { return 0 }
    return prof_now_ns()
}

pub fn prof_glyph_accum(int kind, i64 t0) {
    if t0 == 0 { return }
    var dt = prof_now_ns() - t0
    if kind == 1 { glyph_hash_ns += dt }
    if kind == 2 { glyph_walk_ns += dt }
}

pub fn prof_glyph_record(int chain_len, int depth, int steps) {
    if !prof_glyph_probe() { return }
    glyph_calls += 1
    glyph_chain_len_sum += chain_len
    if chain_len >= 1 && chain_len <= 8 {
        glyph_chain_hist[chain_len - 1] += 1
    } else if chain_len > 8 {
        glyph_chain_hist[8] += 1
    }
    if depth >= 0 {
        glyph_hits += 1
        glyph_depth_sum += depth
        if depth <= 7 {
            glyph_depth_hist[depth] += 1
        } else {
            glyph_depth_hist[8] += 1
        }
    } else {
        glyph_misses += 1
        glyph_miss_steps += steps
    }
}

pub fn prof_glyph_reset() {
    if !prof_glyph_probe() { return }
    glyph_calls = 0
    glyph_hits = 0
    glyph_misses = 0
    glyph_miss_steps = 0
    glyph_chain_len_sum = 0
    glyph_depth_sum = 0
    glyph_hash_ns = 0
    glyph_walk_ns = 0
    for int i = 0; i < 9; i += 1 {
        glyph_chain_hist[i] = 0
        glyph_depth_hist[i] = 0
    }
}

pub fn prof_glyph_snapshot(int frames):[i64; 32] {
    [i64; 32] out = []
    out[0] = glyph_calls
    out[1] = glyph_hits
    out[2] = glyph_misses
    out[3] = glyph_miss_steps
    for int i = 0; i < 9; i += 1 {
        out[4 + i] = glyph_chain_hist[i]
        out[13 + i] = glyph_depth_hist[i]
    }
    out[22] = glyph_hash_ns
    out[23] = glyph_walk_ns
    out[24] = glyph_chain_len_sum
    out[25] = glyph_depth_sum
    return out
}

pub fn prof_ink_snapshot():[i64; 18] {
    [i64; 18] out = []
    out[0] = ink_glyphs
    out[1] = ink_visited
    out[2] = ink_nonzero
    out[3] = ink_cov255
    out[4] = ink_partial
    out[5] = ink_cov0
    out[6] = ink_clipped
    out[7] = ink_runs
    out[8] = ink_r1
    out[9] = ink_r2
    out[10] = ink_r3
    out[11] = ink_r4
    out[12] = ink_r5
    out[13] = ink_r6
    out[14] = ink_r7
    out[15] = ink_r8
    out[16] = ink_r9
    out[17] = ink_max_run_len
    return out
}

pub fn prof_reset() {
    // The stroke probe and the ink probe are independent of
    // CPUI_PAINT_PROFILE: reset them even when the paint profiler is off.
    prof_probe_reset()
    prof_ink_reset()
    prof_glyph_reset()
    if !prof_enabled() { return }
    text_ns = 0
    text_lookup_ns = 0
    text_blend_ns = 0
    text_measure_ns = 0
    ft_cache_hits = 0
    ft_cache_misses = 0
    ft_lookup_ns = 0
    ft_render_ns = 0
    text_ft_calls = 0
    opaque_ns = 0
    edge_ns = 0
    partial_ns = 0
    sdf_ns = 0
    fill_ns = 0
    fill_rect_ns = 0
    fill_rounded_ns = 0
    fill_gradient_ns = 0
    stroke_ns = 0
    line_ns = 0
    circle_ns = 0
    fill_path_ns = 0
    draw_image_ns = 0
    prepaint_ns = 0
    paint_ns = 0
    damage_ns = 0
    blend_calls = 0
    edge_calls = 0
    partial_calls = 0
    opaque_calls = 0
    opaque_pixels = 0
    sdf_calls = 0
}

pub fn prof_is_enabled():bool { return prof_enabled() }

var prof_skip_paint_v = false
var prof_skip_paint_checked = false

// True only when CPUI_PAINT_PROFILE=1 and CPUI_PAINT_SKIP=1: ui/context.n
// then skips the raster pass entirely (build/layout/damage only), giving
// a paint-free measurement of the frame pipeline. Off by default.
pub fn prof_skip_paint():bool {
    if !prof_enabled() { return false }
    if prof_skip_paint_checked { return prof_skip_paint_v }
    prof_skip_paint_checked = true
    var v = libc.getenv('CPUI_PAINT_SKIP'.to_cstr())
    if v != null {
        var s = v.to_string()
        if s.len() > 0 && s[0] == 49 { prof_skip_paint_v = true }
    }
    return prof_skip_paint_v
}

// Raw counters for the .n bench harness to print. Returns a 40-field
// snapshot: [text_ns, text_lookup_ns, text_blend_ns, text_other_ns,
// text_measure_ns, text_ft_calls, ft_lookup_ns, ft_render_ns,
// ft_cache_hits, ft_cache_misses, opaque_ns, edge_ns, partial_ns,
// sdf_ns, fill_ns, fill_rect_ns, fill_rounded_ns, fill_gradient_ns,
// stroke_ns, line_ns, circle_ns, fill_path_ns, draw_image_ns,
// prepaint_ns, paint_ns, damage_ns, blend_calls, edge_calls,
// partial_calls, opaque_calls, opaque_pixels, sdf_calls, frames]
pub fn prof_snapshot(int frames):[i64; 32] {
    [i64; 32] out = []
    out[0] = text_ns
    out[1] = text_lookup_ns
    out[2] = text_blend_ns
    out[3] = text_ns - text_lookup_ns - text_blend_ns
    out[4] = text_measure_ns
    out[5] = text_ft_calls
    out[6] = ft_lookup_ns
    out[7] = ft_render_ns
    out[8] = ft_cache_hits
    out[9] = ft_cache_misses
    out[10] = opaque_ns
    out[11] = edge_ns
    out[12] = partial_ns
    out[13] = sdf_ns
    out[14] = fill_ns
    out[15] = fill_rect_ns
    out[16] = fill_rounded_ns
    out[17] = fill_gradient_ns
    out[18] = stroke_ns
    out[19] = line_ns
    out[20] = circle_ns
    out[21] = fill_path_ns
    out[22] = draw_image_ns
    out[23] = prepaint_ns
    out[24] = paint_ns
    out[25] = damage_ns
    out[26] = blend_calls
    out[27] = edge_calls
    out[28] = partial_calls
    out[29] = opaque_calls
    out[30] = opaque_pixels
    out[31] = sdf_calls
    return out
}
