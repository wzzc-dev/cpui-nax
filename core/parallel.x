// Parallel row-band rasterization for large rectangular fills.
//
// When an offscreen target is created with with_threads(n>1), canvas_t
// stores the worker count and fill_rect fans the y-range out across OS
// threads via libuv (uv_thread_create). Each worker owns a disjoint
// band of rows and writes pixels directly through the same per-pixel
// math as the serial path, so output is pixel-identical. Threads are
// started lazily on the first eligible fill and joined before the
// caller continues; parallel_workers() reports how many actually
// started. Everything else (rounded shapes, gradients, text, paths,
// images) stays serial.
//
// The worker function runs in .x (no GC): it never allocates, never
// touches Nax collections, and only reads the immutable job record.

import libc

#linkid uv_thread_create
fn uv_thread_create(anyptr tid, anyptr entry, anyptr arg):int
#linkid uv_thread_join
fn uv_thread_join(anyptr tid):void

// One fill job: pixels are premultiplied u32 (R,G,B,A), row-major,
// `stride` pixels per row. Only rows [y0, y1) are written.
pub type fill_job_t = struct {
    anyptr pixels = 0 as anyptr
    int stride = 0
    int x0 = 0
    int x1 = 0
    int y0 = 0
    int y1 = 0
    f32 rx0 = 0.0
    f32 rx1 = 0.0
    f32 ry0 = 0.0
    f32 ry1 = 0.0
    u32 color = 0
}

pub type worker_arg_t = struct {
    anyptr job = 0 as anyptr
    int band_y0 = 0
    int band_y1 = 0
    anyptr tid = 0 as anyptr
}

pub type par_worker_fn = fn(anyptr):void

// Per-pixel coverage math shared with canvas_t.fill_rect: the overlap
// of the pixel cell [px, px+1) with [rx0, rx1) (same for y).
fn par_overlap(f32 a0, f32 a1, f32 b0, f32 b1):f32 {
    var lo = a0
    if b0 > lo { lo = b0 }
    var hi = a1
    if b1 < hi { hi = b1 }
    var d = hi - lo
    if d < 0.0 { return 0.0 }
    return d
}

fn par_clamp_f(f32 x, f32 lo, f32 hi):f32 {
    if x < lo { return lo }
    if x > hi { return hi }
    return x
}

// Blends `color` (raw R,G,B,A bytes) over the destination pixel at
// (x, y) with coverage, replicating canvas_t.blend_at bit for bit
// (including the +127 rounding) so parallel output is pixel-identical.
fn par_blend(anyptr pixels, int stride, int x, int y, u32 color, f32 coverage) {
    var cov = par_clamp_f(coverage, 0.0, 1.0)
    if cov <= 0.0 { return }
    var cov_i = (cov * 255.0 + 0.5) as int
    var cov_a = (cov_i * (color & 255 as u32) as int + 127) / 255
    if cov_a <= 0 { return }
    var keep = 255 - cov_a
    var addr = pixels + (((y * stride + x) * 4) as anyptr)
    var dst = *(addr as ptr<u32>)
    var dr = ((dst >> 24) & 255 as u32) as int
    var dg = ((dst >> 16) & 255 as u32) as int
    var db = ((dst >> 8) & 255 as u32) as int
    var da = (dst & 255 as u32) as int
    var cr = ((color >> 24) & 255 as u32) as int
    var cg = ((color >> 16) & 255 as u32) as int
    var cb = ((color >> 8) & 255 as u32) as int
    var out_r = (cr * cov_a + 127) / 255 + (dr * keep + 127) / 255
    var out_g = (cg * cov_a + 127) / 255 + (dg * keep + 127) / 255
    var out_b = (cb * cov_a + 127) / 255 + (db * keep + 127) / 255
    var out_a = cov_a + (da * keep + 127) / 255
    if out_r > 255 { out_r = 255 }
    if out_g > 255 { out_g = 255 }
    if out_b > 255 { out_b = 255 }
    if out_a > 255 { out_a = 255 }
    *(addr as ptr<u32>) = (out_r as u32) << 24 | (out_g as u32) << 16 | (out_b as u32) << 8 | out_a as u32
}

fn par_fill_rows(anyptr job_ptr, int y0, int y1) {
    var job = *(job_ptr as ptr<fill_job_t>)
    for int y = y0; y < y1; y += 1 {
        var fy0 = y as f32
        var fy1 = fy0 + 1.0
        var cov_y = par_clamp_f(par_overlap(fy0, fy1, job.ry0, job.ry1), 0.0, 1.0)
        if cov_y <= 0.0 { continue }
        for int x = job.x0; x < job.x1; x += 1 {
            var fx0 = x as f32
            var fx1 = fx0 + 1.0
            var cov_x = par_clamp_f(par_overlap(fx0, fx1, job.rx0, job.rx1), 0.0, 1.0)
            if cov_x <= 0.0 { continue }
            par_blend(job.pixels, job.stride, x, y, job.color, cov_x * cov_y)
        }
    }
}

// Worker entry point (called via uv_thread_create from parallel.n).
// Fills only its own band; never allocates or touches Nax collections.
pub fn par_worker(anyptr arg) {
    var a = *(arg as ptr<worker_arg_t>)
    par_fill_rows(a.job, a.band_y0, a.band_y1)
}

// Dispatch threshold: only fan a fill out when it overwrites at least
// 2^20 device pixels (upstream cpui-render's MIN_BAND_PIXELS). A row
// count alone dispatched many tiny fills whose thread-pool round trip
// cost more than the serial work, making threads=4 slower than threads=1.
const PAR_MIN_PIXELS = 1048576

// Fills rows [job.y0, job.y1) on the calling thread. Exposed so
// parallel.n can run the main band after spawning workers.
pub fn par_fill_band(anyptr job, int y0, int y1) {
    par_fill_rows(job, y0, y1)
}

pub fn par_min_pixels():int { return PAR_MIN_PIXELS }
