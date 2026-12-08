#!/usr/bin/env python3
"""Reference model for jsj/rtl/nes_video.sv scaling, written from the
design notes (not the RTL): compare a captured PPM from tb_nes_video.sv.
Usage: check_video.py frame.ppm ASPECT SMOOTH [HIDE]   (ASPECT 0 8:7, 1 4:3, 2 stretch; HIDE 1: 8-pixel border black)"""
import re, sys
ppm, aspect, smooth = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
hide = len(sys.argv) > 4 and int(sys.argv[4])
import os
src = open(os.path.join(os.path.dirname(os.path.realpath(__file__)), '../../src/nes2hdmi.sv')).read()
pal = {int(a): int(b, 16) for a, b in re.findall(r"NES_PALETTE\[(\d+)\] = 24'h([0-9a-f]+)", src)}

def color(x, y):   # same pattern as the testbench
    if y < 8 or y > 231: return 0x30
    if x < 8 or x > 247: return 0x2A
    return 0x16 if (x ^ y) & 1 else 0x12

def rgb(v): return ((v >> 16) & 255, (v >> 8) & 255, v & 255)
def border(x, y): return hide and (x < 8 or x > 247 or y < 8 or y > 231)
nes = [[(0, 0, 0) if border(x, y) else rgb(pal[color(x, y)]) for x in range(256)] for y in range(240)]

D, S, W, X0 = {0: (20, 7, 732, 146), 1: (25, 8, 800, 112), 2: (4, 1, 1024, 0)}[aspect]   # 2 = stretch
def line(L):
    row, ph = divmod(2 * L, 5)
    if ph == 4:
        if smooth: return [tuple((a + b) >> 1 for a, b in zip(p, q)) for p, q in zip(nes[row], nes[row + 1])]
        return nes[row + 1]
    return nes[row]
exp = []
for L in range(600):
    r = line(L); out = [(0, 0, 0)] * 1024
    for i in range(W):
        s, acc = divmod(i * S, D)
        if acc + S <= D: w = 256
        elif smooth: w = round(256 * (D - acc) / S)
        else: w = 256 if 2 * acc + S < 2 * D else 0
        c = r[s] if s < 256 else (0, 0, 0)
        n = r[s + 1] if s + 1 < 256 else (0, 0, 0)
        out[X0 + i] = tuple((a * w + b * (256 - w)) >> 8 for a, b in zip(c, n))
    exp.append(out)

tok = open(ppm).read().split()
assert tok[:4] == ['P3', '1024', '600', '255'], tok[:4]
vals = list(map(int, tok[4:]))
assert len(vals) == 1024 * 600 * 3, f"captured {len(vals)//3} pixels, want {1024*600}"
bad = 0
for L in range(600):
    for x in range(1024):
        got = tuple(vals[(L * 1024 + x) * 3:(L * 1024 + x) * 3 + 3])
        if got != exp[L][x]:
            if bad < 8: print(f"mismatch line {L} x {x}: got {got} want {exp[L][x]}")
            bad += 1
print(f"aspect={aspect} smooth={smooth}: {bad} mismatching pixels of {1024*600}")
sys.exit(1 if bad else 0)
