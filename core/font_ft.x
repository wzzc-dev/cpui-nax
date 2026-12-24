// FreeType-backed text rendering for cpui-nax.
//
// This module is the only place that talks to FreeType. It is written in
// .x (no GC) so the glyph-cache hot path never allocates through the
// runtime. Text measurement and glyph rasterization go through here when
// FreeType is available; core/text.n and core/frame.n fall back to the
// built-in 5x7 bitmap font when it is not.
//
// FreeType is linked statically (see package.toml [links], prepared by
// scripts/nax.sh). On systems without the static libraries a stub archive
// is prepared instead and every FT_* call below returns an error, so the
// backend reports unavailable and the bitmap fallback stays in charge.
//
// Struct offsets come from the FreeType 26.1 headers and were verified
// with an offsetof probe (FT_FaceRec.glyph=152, FT_GlyphSlotRec.bitmap=152,
// FT_GlyphSlotRec.advance=128, bitmap_left=192, bitmap_top=196).
// FT_Size_Metrics offsets are not used; ascent/descent keep the
// font_metrics formula in core/text.n.

import libc
import "prof.x"

#linkid FT_Init_FreeType
fn ft_init(anyptr library):int
#linkid FT_New_Face
fn ft_new_face(anyptr library, libc.cstr filepath, int face_index, anyptr face):int
#linkid FT_Set_Pixel_Sizes
fn ft_set_pixel_sizes(anyptr face, u32 width, u32 height):int
#linkid FT_Load_Char
fn ft_load_char(anyptr face, u32 char_code, int load_flags):int
#linkid FT_Render_Glyph
fn ft_render_glyph(anyptr slot, int render_mode):int
#linkid FT_Get_Char_Index
fn ft_get_char_index(anyptr face, u32 char_code):u32
#linkid FT_Done_Face
fn ft_done_face(anyptr face):int
#linkid FT_Done_FreeType
fn ft_done_freetype(anyptr library):int

// Load flags / render modes (freetype.h).
const FT_LOAD_DEFAULT = 0
const FT_RENDER_MODE_NORMAL = 0

const FT_FACE_GLYPH_OFF = 152
const FT_SLOT_ADVANCE_OFF = 128
const FT_SLOT_BITMAP_OFF = 152
const FT_SLOT_BITMAP_LEFT_OFF = 192
const FT_SLOT_BITMAP_TOP_OFF = 196

// Face slots, resolved lazily in face_for(). IDs double as cache keys.
pub const FT_FACE_UI = 0
pub const FT_FACE_UI_BOLD = 1
pub const FT_FACE_UI_ITALIC = 2
pub const FT_FACE_UI_BOLD_ITALIC = 3
pub const FT_FACE_MONO = 4
pub const FT_FACE_MONO_BOLD = 5
pub const FT_FACE_CJK = 6
pub const FT_FACE_CJK_BOLD = 7

const FT_MAX_FACES = 8
const FT_CACHE_CAP = 4096

const FT_COV_CAP = 8192

// A rendered glyph, copied out of the FreeType glyph slot so it stays
// valid after the next load. Coverage is one byte per pixel, 0..255,
// row-major with `pitch` bytes per row (cov_len = rows * pitch).
pub type ft_glyph_t = struct {
    int width = 0
    int rows = 0
    int pitch = 0
    int left = 0
    int top = 0
    int cov_len = 0
    [u8; FT_COV_CAP] cov = []
    bool present = false
}

type ft_face_slot_t = struct {
    anyptr handle = null
    bool tried = false
    bool ok = false
    string path = ''
}

pub type ft_cache_entry_t = struct {
    int face_id = -1
    int pixel_size = 0
    int code = 0
    ft_glyph_t glyph = ft_glyph_t{}
    f32 advance = 0.0
    bool valid = false
}

var ft_lib = 0 as anyptr
var ft_lib_tried = false
var ft_lib_ok = false
[ft_face_slot_t; FT_MAX_FACES] ft_faces = []
// Lazily calloc'd cache: a static 4096 x 8 KB array is 33.5 MB of zero
// pages embedded in every binary's .data section. Allocating on first
// use keeps the executable small and the pages untouched until needed.
// Hash index over the ring: FT_INDEX_BUCKETS bucket heads plus a per-slot
// next pointer, so ft_cache_find walks only the few slots sharing a
// bucket instead of all FT_CACHE_CAP entries. The ring and ft_cache_next
// are unchanged (FIFO eviction); the index mirrors exactly the valid
// slots, and ft_cache_store unlinks a slot from its old bucket before
// overwriting it. Both index arrays are lazily calloc'd with ft_cache()
// and initialised to -1 (empty) once.
const FT_INDEX_BUCKETS = 1024

ptr<[ft_cache_entry_t; FT_CACHE_CAP]> ft_cache_ptr = null
[int; FT_INDEX_BUCKETS] ft_index_heads = []
[int; FT_CACHE_CAP] ft_index_nexts = []
var ft_cache_next = 0

fn ft_cache():ptr<[ft_cache_entry_t; FT_CACHE_CAP]> {
    if ft_cache_ptr == null {
        ft_cache_ptr = libc.calloc(1, @sizeof([ft_cache_entry_t; FT_CACHE_CAP]) as u64) as ptr<[ft_cache_entry_t; FT_CACHE_CAP]>
        for int i = 0; i < FT_INDEX_BUCKETS; i += 1 {
            ft_index_heads[i] = -1
        }
        for int i = 0; i < FT_CACHE_CAP; i += 1 {
            ft_index_nexts[i] = -1
        }
    }
    return ft_cache_ptr
}

// Bucket for a cache key. Keyed on exactly the three fields ft_cache_find
// compares (face_id, pixel_size, code); the hash is only a bucket
// selector -- a chain walk still compares all three fields in place, so
// a bucket collision can never return the wrong glyph. Negative values
// (pixel_size < 1 reaches here unclamped) are fine: the int -> u32 cast
// is two's complement and multiplication wraps.
fn ft_cache_bucket(int face_id, int code, int pixel_size):int {
    var h = (code as u32) * 2654435761 as u32 ^ (face_id as u32) * 2246822519 as u32 ^ (pixel_size as u32) * 3266489917 as u32
    h ^= h >> 16
    h *= 2246822519 as u32
    h ^= h >> 13
    return (h >> 22) as int & (FT_INDEX_BUCKETS - 1)
}

fn ft_slot_read_i32(anyptr base, int off):i32 {
    var addr = base + ((off) as anyptr)
    return *(addr as ptr<i32>)
}

fn ft_slot_read_u32(anyptr base, int off):u32 {
    var addr = base + ((off) as anyptr)
    return *(addr as ptr<u32>)
}

fn ft_slot_read_anyptr(anyptr base, int off):anyptr {
    var addr = base + ((off) as anyptr)
    return *(addr as ptr<anyptr>)
}

// Ensures the FreeType library is initialised. Returns true when usable.
pub fn ft_ensure_lib():bool {
    if ft_lib_tried { return ft_lib_ok }
    ft_lib_tried = true
    var buf = libc.malloc(8)
    if buf == null { return false }
    var rc = ft_init(buf)
    if rc != 0 {
        libc.free(buf)
        return false
    }
    ft_lib = *(buf as ptr<anyptr>)
    libc.free(buf)
    if ft_lib == null {
        ft_lib_ok = false
    } else {
        ft_lib_ok = true
    }
    return ft_lib_ok
}

// True when the FreeType backend is usable (library initialises).
pub fn ft_available():bool {
    return ft_ensure_lib()
}

// Candidate paths, tried in order. System fonts only; nothing is bundled.
// Returns the number of candidates written into `out`.
fn ft_candidates(int face_id, ptr<[string; 3]> out):int {
    if face_id == FT_FACE_UI {
        out[0] = '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'
        out[1] = '/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf'
        out[2] = '/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf'
        return 3
    }
    if face_id == FT_FACE_UI_BOLD {
        out[0] = '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'
        out[1] = '/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf'
        out[2] = '/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf'
        return 3
    }
    if face_id == FT_FACE_UI_ITALIC {
        out[0] = '/usr/share/fonts/truetype/dejavu/DejaVuSans-Oblique.ttf'
        out[1] = '/usr/share/fonts/truetype/liberation/LiberationSans-Italic.ttf'
        out[2] = '/usr/share/fonts/truetype/noto/NotoSans-Italic.ttf'
        return 3
    }
    if face_id == FT_FACE_UI_BOLD_ITALIC {
        out[0] = '/usr/share/fonts/truetype/dejavu/DejaVuSans-BoldOblique.ttf'
        out[1] = '/usr/share/fonts/truetype/liberation/LiberationSans-BoldItalic.ttf'
        out[2] = '/usr/share/fonts/truetype/noto/NotoSans-BoldItalic.ttf'
        return 3
    }
    if face_id == FT_FACE_MONO {
        out[0] = '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf'
        out[1] = '/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf'
        out[2] = '/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf'
        return 3
    }
    if face_id == FT_FACE_MONO_BOLD {
        out[0] = '/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf'
        out[1] = '/usr/share/fonts/truetype/liberation/LiberationMono-Bold.ttf'
        out[2] = '/usr/share/fonts/truetype/noto/NotoSansMono-Bold.ttf'
        return 3
    }
    if face_id == FT_FACE_CJK {
        out[0] = '/home/chuang/.local/share/fonts/NotoSansCJKsc-Regular.otf'
        out[1] = '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc'
        out[2] = '/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf'
        return 3
    }
    if face_id == FT_FACE_CJK_BOLD {
        out[0] = '/home/chuang/.local/share/fonts/NotoSansCJKsc-Bold.otf'
        out[1] = '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc'
        out[2] = '/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf'
        return 3
    }
    return 0
}

fn ft_load_face(int face_id):bool {
    if face_id < 0 || face_id >= FT_MAX_FACES { return false }
    if ft_faces[face_id].tried { return ft_faces[face_id].ok }
    ft_faces[face_id].tried = true
    if !ft_ensure_lib() { return false }
    [string; 3] cands = []
    var n = ft_candidates(face_id, &cands)
    for int i = 0; i < n; i += 1 {
        var buf = libc.malloc(8)
        if buf == null { continue }
        var rc = ft_new_face(ft_lib, cands[i].to_cstr(), 0, buf)
        if rc == 0 {
            var face = *(buf as ptr<anyptr>)
            libc.free(buf)
            if face != null {
                ft_faces[face_id].handle = face
                ft_faces[face_id].ok = true
                ft_faces[face_id].path = cands[i]
                return true
            }
        } else {
            libc.free(buf)
        }
    }
    return false
}

pub fn ft_face_ok(int face_id):bool {
    return ft_load_face(face_id)
}

pub fn ft_face_path(int face_id):string {
    if !ft_load_face(face_id) { return '' }
    return ft_faces[face_id].path
}

// Loads and renders one codepoint into a fresh glyph copy, capturing the
// advance from the same glyph-slot load. Returns false when the face is
// unavailable or the glyph is missing (index 0 and no rendered bitmap),
// in which case callers fall back.
fn ft_render(int face_id, int code, int pixel_size, ptr<f32> advance_out):ft_glyph_t {
    var prof_t0 = prof.prof_start()
    var out = ft_glyph_t{}
    *advance_out = 0.0
    if pixel_size < 1 { pixel_size = 1 }
    if code <= 0 { prof.prof_stop(5, prof_t0); return out }
    if !ft_load_face(face_id) { prof.prof_stop(5, prof_t0); return out }
    var face = ft_faces[face_id].handle
    if face == null { prof.prof_stop(5, prof_t0); return out }
    var err = ft_set_pixel_sizes(face, pixel_size as u32, pixel_size as u32)
    if err != 0 { prof.prof_stop(5, prof_t0); return out }
    var idx = ft_get_char_index(face, code as u32)
    if idx == 0 && code != 32 { prof.prof_stop(5, prof_t0); return out }
    var err2 = ft_load_char(face, code as u32, FT_LOAD_DEFAULT)
    if err2 != 0 { prof.prof_stop(5, prof_t0); return out }
    var slot = ft_slot_read_anyptr(face, FT_FACE_GLYPH_OFF)
    if slot == null { prof.prof_stop(5, prof_t0); return out }
    // FT_Vector.advance.x is in 1/64 pixel units.
    var ax = ft_slot_read_i32(slot, FT_SLOT_ADVANCE_OFF) as f32
    *advance_out = ax / 64.0
    var err3 = ft_render_glyph(slot, FT_RENDER_MODE_NORMAL)
    if err3 != 0 { prof.prof_stop(5, prof_t0); return out }
    // FT_Bitmap is an inline struct inside the glyph slot, not a pointer:
    // rows/width/pitch/buffer live at slot + 152 + {0,4,8,16}.
    var rows = ft_slot_read_u32(slot, FT_SLOT_BITMAP_OFF) as int
    var width = ft_slot_read_u32(slot, FT_SLOT_BITMAP_OFF + 4) as int
    var pitch = ft_slot_read_i32(slot, FT_SLOT_BITMAP_OFF + 8) as int
    if width <= 0 || rows <= 0 || pitch < width { prof.prof_stop(5, prof_t0); return out }
    if rows * pitch > FT_COV_CAP { prof.prof_stop(5, prof_t0); return out }
    var buffer = ft_slot_read_anyptr(slot, FT_SLOT_BITMAP_OFF + 16)
    if buffer == null { prof.prof_stop(5, prof_t0); return out }
    var left = ft_slot_read_i32(slot, FT_SLOT_BITMAP_LEFT_OFF) as int
    var top = ft_slot_read_i32(slot, FT_SLOT_BITMAP_TOP_OFF) as int
    // Copy row by row with libc.memcpy into a scratch buffer, then read
    // back through that buffer (byte-by-byte reads straight off the
    // FreeType buffer crashed in probing; memcpy first is safe).
    var scratch = libc.malloc((rows * pitch) as u64)
    if scratch == null { prof.prof_stop(5, prof_t0); return out }
    for int y = 0; y < rows; y += 1 {
        var saddr = buffer + ((y * pitch) as anyptr)
        var daddr = scratch + ((y * pitch) as anyptr)
        libc.memcpy(daddr, saddr, width as u64)
    }
    for int i = 0; i < rows * pitch; i += 1 {
        var addr = scratch + ((i) as anyptr)
        out.cov[i] = *(addr as ptr<u8>)
    }
    libc.free(scratch)
    out.width = width
    out.rows = rows
    out.pitch = pitch
    out.left = left
    out.top = top
    out.cov_len = rows * pitch
    out.present = true
    prof.prof_stop(5, prof_t0)
    return out
}

// Finds the cache slot for (face_id, pixel_size, code), or -1. Walks
// only the hash bucket's chain (a handful of entries, not all
// FT_CACHE_CAP) and reads the scalar fields in place: copying a whole
// ft_cache_entry_t (an 8 KB ft_glyph_t) per probed entry made every
// lookup copy tens of MB before it could hit, which dominated text
// measurement. The chain holds exactly the valid slots stored under
// this key's hash, and the field comparison is the same one the old
// linear scan used, so a hit here is the same slot (hence the same
// glyph and advance) the scan would have returned.
fn ft_cache_find(int face_id, int code, int pixel_size):int {
    var cache = ft_cache()
    if prof.prof_glyph_probe() {
        // Measurement only (CPUI_GLYPH_PROBE=1): time the hash and the
        // chain walk separately and record the full chain length plus
        // hit depth / miss steps. Walks the whole chain so chain_len is
        // exact; the production path below stops at the first hit.
        var ht0 = prof.prof_glyph_start()
        var bucket = ft_cache_bucket(face_id, code, pixel_size)
        prof.prof_glyph_accum(1, ht0)
        var wt0 = prof.prof_glyph_start()
        var found = -1
        var depth = 0
        var chain_len = 0
        var idx = ft_index_heads[bucket]
        for idx >= 0 {
            chain_len += 1
            if cache[idx].valid && cache[idx].face_id == face_id && cache[idx].pixel_size == pixel_size && cache[idx].code == code {
                if found < 0 { found = idx }
            } else {
                depth += 1
            }
            idx = ft_index_nexts[idx]
        }
        prof.prof_glyph_accum(2, wt0)
        if found >= 0 {
            prof.prof_glyph_record(chain_len, depth, chain_len)
        } else {
            prof.prof_glyph_record(chain_len, -1, chain_len)
        }
        return found
    }
    var found = -1
    var idx = ft_index_heads[ft_cache_bucket(face_id, code, pixel_size)]
    for idx >= 0 && found < 0 {
        if cache[idx].valid && cache[idx].face_id == face_id && cache[idx].pixel_size == pixel_size && cache[idx].code == code {
            found = idx
        } else {
            idx = ft_index_nexts[idx]
        }
    }
    return found
}

fn ft_cache_store(int face_id, int code, int pixel_size, ft_glyph_t g, f32 adv) {
    var cache = ft_cache()
    var slot_idx = ft_cache_next
    ft_cache_next = (ft_cache_next + 1) % FT_CACHE_CAP
    // Unlink the slot from the bucket chain of its previous key first,
    // so FIFO eviction stays identical: once overwritten, the old key
    // misses exactly as it would have under the linear scan.
    if cache[slot_idx].valid {
        var old_bucket = ft_cache_bucket(cache[slot_idx].face_id, cache[slot_idx].code, cache[slot_idx].pixel_size)
        var prev = -1
        var found = false
        for int idx = ft_index_heads[old_bucket]; idx >= 0 && !found; idx = ft_index_nexts[idx] {
            if idx == slot_idx {
                found = true
            } else {
                prev = idx
            }
        }
        if found {
            if prev < 0 {
                ft_index_heads[old_bucket] = ft_index_nexts[slot_idx]
            } else {
                ft_index_nexts[prev] = ft_index_nexts[slot_idx]
            }
            ft_index_nexts[slot_idx] = -1
        }
    }
    cache[slot_idx] = ft_cache_entry_t{
        face_id: face_id,
        pixel_size: pixel_size,
        code: code,
        glyph: g,
        advance: adv,
        valid: true,
    }
    var bucket = ft_cache_bucket(face_id, code, pixel_size)
    ft_index_nexts[slot_idx] = ft_index_heads[bucket]
    ft_index_heads[bucket] = slot_idx
}

// Advance-only lookup for text measurement. Renders (and caches) on a miss,
// but returns only the advance, so callers never pay the 8 KB glyph copy
// that ft_glyph returns. Returns 0.0 when the glyph is missing.
// Misses are cached too (present=false, advance=0): space is a legitimate
// blank glyph whose ft_render returns not-present, so without negative
// caching every space in every measurement re-ran FT_Load_Char and
// FT_Render_Glyph (~100 us per call, measured).
pub fn ft_glyph_advance(int face_id, int code, int pixel_size):f32 {
    var prof_t0 = prof.prof_start()
    var hit = ft_cache_find(face_id, code, pixel_size)
    if hit >= 0 {
        if prof_t0 != 0 { prof.prof_hit() }
        prof.prof_stop(4, prof_t0)
        return ft_cache()[hit].advance
    }
    if prof_t0 != 0 { prof.prof_miss() }
    var adv = 0.0 as f32
    var g = ft_render(face_id, code, pixel_size, &adv)
    if !g.present {
        ft_cache_store(face_id, code, pixel_size, g, 0.0)
        prof.prof_stop(4, prof_t0)
        return 0.0
    }
    ft_cache_store(face_id, code, pixel_size, g, adv)
    prof.prof_stop(4, prof_t0)
    return adv
}

// Returns a cached (glyph, advance) pair for a codepoint. The advance is
// in font units at the requested pixel size, converted to logical pixels
// by dividing by the face's units_per_EM (read once per load).
pub fn ft_glyph(int face_id, int code, int pixel_size, ptr<f32> advance_out):ft_glyph_t {
    var prof_t0 = prof.prof_start()
    var hit = ft_cache_find(face_id, code, pixel_size)
    if hit >= 0 {
        if prof_t0 != 0 { prof.prof_hit() }
        prof.prof_stop(4, prof_t0)
        *advance_out = ft_cache()[hit].advance
        return ft_cache()[hit].glyph
    }
    if prof_t0 != 0 { prof.prof_miss() }
    var adv = 0.0 as f32
    var g = ft_render(face_id, code, pixel_size, &adv)
    if !g.present {
        *advance_out = 0.0
        prof.prof_stop(4, prof_t0)
        return g
    }
    ft_cache_store(face_id, code, pixel_size, g, adv)
    *advance_out = adv
    prof.prof_stop(4, prof_t0)
    return g
}

fn ft_slot_read_u16(anyptr base, int off):u16 {
    var addr = base + ((off) as anyptr)
    return *(addr as ptr<u16>)
}
