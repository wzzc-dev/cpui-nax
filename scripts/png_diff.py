#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Pure-stdlib PNG pixel differ for the cpui-nax snapshot harness.

Decodes 8-bit RGB/RGBA PNGs (color types 0, 2, 4, 6) with all five filter
types, then compares two images pixel by pixel.

Usage:
    python3 -I scripts/png_diff.py GOLDEN ACTUAL [--max-diff N] [--max-channel-delta D]

Exit 0 when the images match within tolerance, 1 on mismatch, 2 on usage or
decode error. On mismatch prints differing-pixel count, percentage, maximum
channel delta, and the first few differing coordinates.

Channel comparison: a pixel counts as different only when at least one
channel delta exceeds --max-channel-delta (default 0 = exact match).
"""
import struct
import sys
import zlib


def _paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def decode_png(path):
    with open(path, "rb") as fh:
        data = fh.read()
    if len(data) < 8 or data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path}: not a PNG file")
    pos = 8
    width = height = bit_depth = color_type = None
    idat = bytearray()
    while pos + 8 <= len(data):
        length, ctype = struct.unpack(">I4s", data[pos:pos + 8])
        pos += 8
        chunk = data[pos:pos + length]
        pos += length + 4  # skip CRC
        if ctype == b"IHDR":
            width, height, bit_depth, color_type = struct.unpack(">IIBB", chunk[:10])
        elif ctype == b"IDAT":
            idat += chunk
        elif ctype == b"IEND":
            break
    if width is None:
        raise ValueError(f"{path}: missing IHDR")
    if bit_depth != 8 or color_type not in (0, 2, 4, 6):
        raise ValueError(
            f"{path}: unsupported PNG bit_depth={bit_depth} color_type={color_type} "
            "(expected 8-bit gray/RGB/gray+alpha/RGBA)")
    channels = {0: 1, 2: 3, 4: 2, 6: 4}[color_type]
    raw = zlib.decompress(bytes(idat))
    stride = width * channels
    pixels = bytearray(width * height * channels)
    prev = bytearray(stride)
    src = 0
    for y in range(height):
        ftype = raw[src]
        src += 1
        line = bytearray(raw[src:src + stride])
        src += stride
        if ftype == 1:  # Sub
            for i in range(channels, stride):
                line[i] = (line[i] + line[i - channels]) & 0xFF
        elif ftype == 2:  # Up
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif ftype == 3:  # Average
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:  # Paeth
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                up_left = prev[i - channels] if i >= channels else 0
                line[i] = (line[i] + _paeth(left, prev[i], up_left)) & 0xFF
        elif ftype != 0:
            raise ValueError(f"{path}: unknown PNG filter type {ftype}")
        pixels[y * stride:(y + 1) * stride] = line
        prev = line
    return width, height, channels, bytes(pixels)


def main(argv):
    max_diff = 0
    max_delta = 0
    positional = []
    i = 1
    while i < len(argv):
        arg = argv[i]
        if arg == "--max-diff" and i + 1 < len(argv):
            max_diff = int(argv[i + 1]); i += 2
        elif arg == "--max-channel-delta" and i + 1 < len(argv):
            max_delta = int(argv[i + 1]); i += 2
        elif arg.startswith("--"):
            print(f"png_diff: unknown option {arg}", file=sys.stderr)
            return 2
        else:
            positional.append(arg); i += 1
    if len(positional) != 2:
        print("usage: png_diff.py GOLDEN ACTUAL [--max-diff N] [--max-channel-delta D]",
              file=sys.stderr)
        return 2
    try:
        gw, gh, gc, gpix = decode_png(positional[0])
        aw, ah, ac, apix = decode_png(positional[1])
    except (OSError, ValueError, zlib.error) as exc:
        print(f"png_diff: {exc}", file=sys.stderr)
        return 2
    if (gw, gh, gc) != (aw, ah, ac):
        print(f"png_diff: dimension/channel mismatch: golden {gw}x{gh} ch={gc} "
              f"vs actual {aw}x{ah} ch={ac}")
        return 1
    diff = 0
    worst = 0
    first = []
    n = len(gpix)
    for idx in range(0, n, gc):
        d = 0
        for k in range(gc):
            dd = abs(gpix[idx + k] - apix[idx + k])
            if dd > d:
                d = dd
        if d > worst:
            worst = d
        if d > max_delta:
            diff += 1
            if len(first) < 5:
                px = (idx // gc) % gw
                py = (idx // gc) // gw
                first.append(f"({px},{py}) golden={list(gpix[idx:idx + gc])} "
                             f"actual={list(apix[idx:idx + gc])}")
    total = gw * gh
    pct = (100.0 * diff / total) if total else 0.0
    print(f"png_diff: {positional[0]} vs {positional[1]}: "
          f"{diff} differing pixel(s) of {total} ({pct:.4f}%), "
          f"max channel delta {worst} (tolerance: <= {max_diff} pixels, "
          f"delta > {max_delta})")
    for item in first:
        print(f"  first diff: {item}")
    return 0 if diff <= max_diff else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
