#!/usr/bin/env python3
"""Decode the mock Loki's captured push bodies (snappy-framed protobuf) to readable text.
Usage: decode_bodies.py loki-bodies.bin   -> prints printable runs of every decoded push."""
import re, sys


def snappy_decompress(b):
    i = n = s = 0
    while True:
        c = b[i]; i += 1
        n |= (c & 0x7F) << s; s += 7
        if not c & 0x80:
            break
    out = bytearray()
    while i < len(b):
        t = b[i]; i += 1; k = t & 3
        if k == 0:
            l = t >> 2
            if l < 60:
                l += 1
            else:
                nb = l - 59
                l = int.from_bytes(b[i:i + nb], "little") + 1; i += nb
            out += b[i:i + l]; i += l
        else:
            if k == 1:
                l = ((t >> 2) & 7) + 4; o = ((t >> 5) << 8) | b[i]; i += 1
            elif k == 2:
                l = (t >> 2) + 1; o = int.from_bytes(b[i:i + 2], "little"); i += 2
            else:
                l = (t >> 2) + 1; o = int.from_bytes(b[i:i + 4], "little"); i += 4
            for _ in range(l):
                out.append(out[-o])
    return bytes(out)


for body in open(sys.argv[1], "rb").read().split(b"\n--END--\n"):
    if not body.strip():
        continue
    try:
        data = snappy_decompress(body.rstrip(b"\n"))
    except Exception as exc:  # malformed body is itself a test failure signal
        print("DECODE-ERROR", exc)
        continue
    for run in re.findall(rb"[ -~]{4,}", data):
        print(run.decode())
