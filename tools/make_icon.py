#!/usr/bin/env python3
"""Generate the plugin icon (own artwork, MIT) with the standard library only.
A dark rounded square with three log lines flowing into an arrow."""
import struct, zlib, sys

N = 256          # output size
SS = 4           # supersampling factor
W = N * SS

BG = (31, 36, 48)
ACCENT = (255, 140, 40)
SOFT = (230, 233, 240)


def inside_round_rect(x, y, x0, y0, x1, y1, r):
    if x < x0 or x > x1 or y < y0 or y > y1:
        return False
    cx = min(max(x, x0 + r), x1 - r)
    cy = min(max(y, y0 + r), y1 - r)
    return (x - cx) ** 2 + (y - cy) ** 2 <= r * r


def in_arrow(x, y):
    # chevron pointing right: two thick strokes meeting at (cx, cy)
    cx, cy, half, th = 198, 128, 46, 14
    for sgn in (-1, 1):
        # stroke from (cx-half, cy+sgn*half) to (cx, cy)
        ax, ay, bx, by = cx - half, cy + sgn * half, cx, cy
        dx, dy = bx - ax, by - ay
        t = max(0.0, min(1.0, ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy)))
        px, py = ax + t * dx, ay + t * dy
        if (x - px) ** 2 + (y - py) ** 2 <= th * th:
            return True
    return False


def pixel(xf, yf):
    x, y = xf / SS, yf / SS
    if not inside_round_rect(x, y, 8, 8, N - 8, N - 8, 44):
        return None
    # three log lines (rounded bars), decreasing length
    for (by, bl, col) in ((78, 120, SOFT), (122, 150, SOFT), (166, 96, SOFT)):
        if inside_round_rect(x, y, 44, by - 9, 44 + bl, by + 9, 9):
            return col
    if in_arrow(x, y):
        return ACCENT
    return BG


def main(path):
    rows = []
    for j in range(N):
        row = bytearray([0])
        for i in range(N):
            acc = [0, 0, 0, 0]
            for sj in range(SS):
                for si in range(SS):
                    c = pixel(i * SS + si, j * SS + sj)
                    if c is not None:
                        acc[0] += c[0]; acc[1] += c[1]; acc[2] += c[2]; acc[3] += 1
            if acc[3] == 0:
                row += bytes((0, 0, 0, 0))
            else:
                n = acc[3]
                row += bytes((acc[0] // n, acc[1] // n, acc[2] // n, 255 * n // (SS * SS)))
        rows.append(bytes(row))
    raw = b"".join(rows)

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", N, N, 8, 6, 0, 0, 0)) \
        + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(path, "wb") as fh:
        fh.write(png)
    print(f"wrote {path} ({len(png)} bytes)")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "assets/grafana-alloy.png")
