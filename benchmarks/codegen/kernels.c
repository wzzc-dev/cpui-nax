/* Code-generation reference kernels for cpui-nax (see report.md).
 *
 * Each kernel mirrors the Nax version in benchmarks/codegen/codegen.n
 * algorithmically. The C binary prints one `kernel=<name> run=<k> ns=<n>`
 * line per run plus a `kernel=<name> checksum=<v>` line, so the same
 * median-of-5 runner can be used.
 *
 *   kernels intloop   sum + dot-product over int arrays, 1M elements
 *   kernels fill      opaque u32 fill of an 800x600 buffer + read-back
 *   kernels blend     per-pixel alpha blend over an 800x600 buffer
 *   kernels textscan  per-byte scan / advance accumulation over 4 KB
 *   kernels call      rect-overlap predicate called 10M times
 *
 * Timing uses clock_gettime(CLOCK_MONOTONIC). Buffers are preallocated
 * outside the timed region. The checksum is printed so the compiler
 * cannot eliminate the work.
 */
#define _POSIX_C_SOURCE 199309L
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int bench_intloop(int runs, int reps) {
    const int n = 1000000;
    int *a = malloc((size_t)n * sizeof(int));
    int *b = malloc((size_t)n * sizeof(int));
    for (int i = 0; i < n; i++) {
        a[i] = i * 3 + 1;
        b[i] = i * 7 + 2;
    }
    int64_t checksum = 0;
    for (int r = 0; r < runs; r++) {
        int64_t t0 = now_ns();
        for (int k = 0; k < reps; k++) {
            int64_t s = 0;
            int64_t d = 0;
            for (int i = 0; i < n; i++) {
                s += a[i];
                d += (int64_t)a[i] * b[i];
            }
            checksum += s + d;
        }
        int64_t t1 = now_ns();
        printf("kernel=intloop run=%d ns=%lld\n", r, (long long)(t1 - t0));
    }
    printf("kernel=intloop checksum=%lld\n", (long long)checksum);
    free(a);
    free(b);
    return 0;
}

static int bench_fill(int runs, int reps) {
    const int w = 800, h = 600, n = w * h;
    uint32_t *px = calloc((size_t)n, sizeof(uint32_t));
    const uint32_t packed = (200u << 24) | (100u << 16) | (50u << 8) | 255u;
    int64_t checksum = 0;
    for (int r = 0; r < runs; r++) {
        int64_t t0 = now_ns();
        for (int k = 0; k < reps; k++) {
            for (int i = 0; i < n; i++) {
                px[i] = packed;
            }
            int64_t s = 0;
            for (int i = 0; i < n; i++) {
                s += px[i];
            }
            checksum += s;
        }
        int64_t t1 = now_ns();
        printf("kernel=fill run=%d ns=%lld\n", r, (long long)(t1 - t0));
    }
    printf("kernel=fill checksum=%lld\n", (long long)checksum);
    free(px);
    return 0;
}

static uint32_t blend_pixel(uint32_t dst, int sr, int sg, int sb, int sa) {
    int keep = 255 - sa;
    int dr = (int)((dst >> 24) & 0xffu);
    int dg = (int)((dst >> 16) & 0xffu);
    int db = (int)((dst >> 8) & 0xffu);
    int da = (int)(dst & 0xffu);
    int out_red = (sr * sa + 127) / 255 + (dr * keep + 127) / 255;
    int out_green = (sg * sa + 127) / 255 + (dg * keep + 127) / 255;
    int out_blue = (sb * sa + 127) / 255 + (db * keep + 127) / 255;
    int out_alpha = sa + (da * keep + 127) / 255;
    if (out_red > 255) out_red = 255;
    if (out_green > 255) out_green = 255;
    if (out_blue > 255) out_blue = 255;
    if (out_alpha > 255) out_alpha = 255;
    return ((uint32_t)out_red << 24) | ((uint32_t)out_green << 16) |
           ((uint32_t)out_blue << 8) | (uint32_t)out_alpha;
}

static int bench_blend(int runs, int reps) {
    const int w = 800, h = 600, n = w * h;
    uint32_t *px = malloc((size_t)n * sizeof(uint32_t));
    for (int i = 0; i < n; i++) {
        px[i] = (10u << 24) | (20u << 16) | (30u << 8) | 255u;
    }
    int64_t checksum = 0;
    for (int r = 0; r < runs; r++) {
        int64_t t0 = now_ns();
        for (int k = 0; k < reps; k++) {
            for (int i = 0; i < n; i++) {
                px[i] = blend_pixel(px[i], 200, 100, 50, 128);
            }
            int64_t s = 0;
            for (int i = 0; i < n; i++) {
                s += px[i];
            }
            checksum += s;
        }
        int64_t t1 = now_ns();
        printf("kernel=blend run=%d ns=%lld\n", r, (long long)(t1 - t0));
    }
    printf("kernel=blend checksum=%lld\n", (long long)checksum);
    free(px);
    return 0;
}

static int bench_textscan(int runs, int reps) {
    char s[4097];
    memset(s, 'a', 4096);
    s[4096] = '\0';
    int64_t checksum = 0;
    for (int r = 0; r < runs; r++) {
        int64_t t0 = now_ns();
        for (int k = 0; k < reps; k++) {
            double advance = 0.0;
            int count = 0;
            for (int i = 0; i < 4096; i++) {
                int b = (unsigned char)s[i];
                if (b >= 48 && b <= 57) {
                    advance += 5.0;
                } else if (b >= 65 && b <= 90) {
                    advance += 7.5;
                } else if (b >= 97 && b <= 122) {
                    advance += 6.0;
                } else {
                    advance += 3.0;
                }
                count += 1;
            }
            checksum += count + (int64_t)advance;
        }
        int64_t t1 = now_ns();
        printf("kernel=textscan run=%d ns=%lld\n", r, (long long)(t1 - t0));
    }
    printf("kernel=textscan checksum=%lld\n", (long long)checksum);
    return 0;
}

static int rects_overlap(float x0, float y0, float w0, float h0,
                         float x1, float y1, float w1, float h1) {
    if (x0 + w0 <= x1) return 0;
    if (x1 + w1 <= x0) return 0;
    if (y0 + h0 <= y1) return 0;
    if (y1 + h1 <= y0) return 0;
    return 1;
}

static int bench_call(int runs, int reps) {
    int64_t checksum = 0;
    for (int r = 0; r < runs; r++) {
        int64_t t0 = now_ns();
        for (int k = 0; k < reps; k++) {
            int hits = 0;
            for (int i = 0; i < 10000000; i++) {
                if (rects_overlap(i * 0.1f, 10.0f, 24.0f, 24.0f,
                                  100.0f, 10.0f, 24.0f, 24.0f)) {
                    hits += 1;
                }
            }
            checksum += hits;
        }
        int64_t t1 = now_ns();
        printf("kernel=call run=%d ns=%lld\n", r, (long long)(t1 - t0));
    }
    printf("kernel=call checksum=%lld\n", (long long)checksum);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        printf("usage: kernels <intloop|fill|blend|textscan|call>\n");
        return 1;
    }
    int runs = 5;
    if (strcmp(argv[1], "intloop") == 0) {
        return bench_intloop(runs, 20);
    } else if (strcmp(argv[1], "fill") == 0) {
        return bench_fill(runs, 50);
    } else if (strcmp(argv[1], "blend") == 0) {
        return bench_blend(runs, 20);
    } else if (strcmp(argv[1], "textscan") == 0) {
        return bench_textscan(runs, 200);
    } else if (strcmp(argv[1], "call") == 0) {
        return bench_call(runs, 3);
    }
    printf("unknown kernel: %s\n", argv[1]);
    return 1;
}
