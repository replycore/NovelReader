#!/usr/bin/env python3
"""IW44 (DjVu BG44/FG44) reference decoder -- VERIFICATION ONLY, not shipped.

Independent implementation from the DjVu v3 specification (LizardTech,
Nov 2005) Appendix 1 (IW44, section 10) and Appendix 3 (Z'-coder, Table 9),
with spec errata settled by pixel-for-pixel differential testing against
DjVuLibre tools used purely as a black-box oracle (c44 to encode,
ddjvu -format=ppm/pgm to render).  No DjVuLibre code was copied.

Errata / rules the spec text alone does not settle, as verified:
  * Z' pass-through split is 0x8000 + 3A/8 for IW44 (BZZ uses A/2);
    MPS is decoded when C >= Z and its state moves only when A >= theta
    AND the new interval renormalizes (Z >= 0x8000).
  * Table 9 state 191 lambda is 39, not 38: with 38, random-noise pages
    desync around slice 96; with 39 every oracle sample is byte-exact.
    (Other Table 9 misprint corrections are shared with bzz_reference.py.)
  * Bucket context counts parent coefficients that are NOT zero
    (spec 10.5.3.1 says zero), capped at 3; band 0 uses count 0.
  * Activation contexts split on the bucket's ACTIVE flag, not the
    block band's (spec 10.5.4.1 says block).
  * A newly active coefficient is set to 11/8 of its step (spec: 3/2).
  * Refinement sets the magnitude to the midpoint of the chosen half of
    its interval: keep bits above 2s, add 3s/2 (bit 1) or s/2 (bit 0)
    (spec 10.5.5's +/-s/2 only agrees at an interval midpoint).
  * Inverse-wavelet prediction (four-tap) is
    c + floor((9(c-1 + c+1) - (c-3 + c+3) + 8) / 16); the lifting
    (update) pass is c - floor((9(c-1 + c+1) - (c-3 + c+3) + 16) / 32)
    with zero-filled taps outside the row/column, except that in rows
    of 4..7 samples the odd taps past the end (indices 5, 7) read as
    copies of the row's last odd sample.  Two-tap prediction at an edge
    is c + floor((c-1 + c+1 + 1) / 2); at the very end, c + c-1.
  * Samples are kept in 16 bits through the inverse transform (wrap,
    not clamp).  No oracle sample overflowed, so this follows the
    publicly documented behaviour rather than local measurement.
  * YCbCr -> RGB: R = Y + Cr + floor(Cr/2),
    G = Y - floor(Cb/4) - floor(3Cr/4), B = Y + 2Cb - floor(Cb/4),
    clamped to 0..255 (spec 10.6.7 prints B = Y + 7Cb/4).
    Grayscale output is 127 - V with V clamped to -128..127.
  * Chroma-delay byte bit 7 clear (color only) means half-resolution
    chroma: coefficients are still coded on the full grid, but the
    rendered Cb/Cr sample for a pixel is the reconstructed sample at
    the even coordinates (bottom-left origin) of its 2x2 cell.
  * A chunk may carry zero data bytes (early slices whose decisions
    are all "no"): the Z' decoder then reads the spec's 1-bit padding,
    which evolves contexts and step sizes exactly as the encoder did.
    Contexts, band counters, step sizes and the chroma-delay counter
    persist across chunks; only the Z' arithmetic state resets.

Usage: iw44_reference.py input.djvu output.ppm|output.pgm
  Extracts the first BG44 (else FG44) layer's chunks from a DjVu file
  and writes the decoded layer (color -> P6, grayscale -> P5).
Library: decode_chunks(chunks) -> (width, height, is_color, pixels)
  chunks are raw BG44/FG44 chunk payloads in order, first one carrying
  the 9-byte header.  Fewer chunks/slices than the encoder wrote decode
  to the corresponding progressive (blurrier) image.
"""

import struct
import sys

# Table 9: (delta, theta, mu_next_on_mps, lambda_next_on_lps), states 0..250.
# MPS is the state's low bit.  State 191 lambda corrected to 39 (see above).
ZP_TABLE = [
    (32768, 0, 84, 145), (32768, 0, 3, 4), (32768, 0, 4, 3),
    (27581, 4261, 5, 1), (27581, 4261, 6, 2), (23877, 7976, 7, 3),
    (23877, 7976, 8, 4), (20921, 11219, 9, 5), (20921, 11219, 10, 6),
    (18451, 14051, 11, 7), (18451, 14051, 12, 8), (16341, 16524, 13, 9),
    (16341, 16524, 14, 10), (14513, 18685, 15, 11), (14513, 18685, 16, 12),
    (12917, 20573, 17, 13), (12917, 20573, 18, 14), (11517, 22224, 19, 15),
    (11517, 22224, 20, 16), (10277, 23665, 21, 17), (10277, 23665, 22, 18),
    (9131, 24923, 23, 19), (9131, 24923, 24, 20), (8071, 26021, 25, 21),
    (8071, 26021, 26, 22), (7099, 26978, 27, 23), (7099, 26978, 28, 24),
    (6213, 27810, 29, 25), (6213, 27810, 30, 26), (5411, 28532, 31, 27),
    (5411, 28532, 32, 28), (4691, 29158, 33, 29), (4691, 29158, 34, 30),
    (4047, 29700, 35, 31), (4047, 29700, 36, 32), (3477, 30166, 37, 33),
    (3477, 30166, 38, 34), (2973, 30568, 39, 35), (2973, 30568, 40, 36),
    (2531, 30914, 41, 37), (2531, 30914, 42, 38), (2145, 31210, 43, 39),
    (2145, 31210, 44, 40), (1809, 31463, 45, 41), (1809, 31463, 46, 42),
    (1521, 31678, 47, 43), (1521, 31678, 48, 44), (1273, 31861, 49, 45),
    (1273, 31861, 50, 46), (1061, 32015, 51, 47), (1061, 32015, 52, 48),
    (881, 32145, 53, 49), (881, 32145, 54, 50), (729, 32254, 55, 51),
    (729, 32254, 56, 52), (601, 32346, 57, 53), (601, 32346, 58, 54),
    (493, 32422, 59, 55), (493, 32422, 60, 56), (403, 32486, 61, 57),
    (403, 32486, 62, 58), (329, 32538, 63, 59), (329, 32538, 64, 60),
    (267, 32581, 65, 61), (267, 32581, 66, 62), (213, 32619, 67, 63),
    (213, 32619, 68, 64), (165, 32653, 69, 65), (165, 32653, 70, 66),
    (123, 32682, 71, 67), (123, 32682, 72, 68), (87, 32707, 73, 69),
    (87, 32707, 74, 70), (59, 32727, 75, 71), (59, 32727, 76, 72),
    (35, 32743, 77, 73), (35, 32743, 78, 74), (19, 32754, 79, 75),
    (19, 32754, 80, 76), (7, 32762, 81, 77), (7, 32762, 82, 78),
    (1, 32767, 81, 79), (1, 32767, 82, 80), (22165, 0, 9, 85),
    (9454, 0, 86, 226), (32768, 0, 5, 6), (3376, 0, 88, 176),
    (18458, 0, 89, 143), (1153, 0, 90, 138), (13689, 0, 91, 141),
    (378, 0, 92, 112), (9455, 0, 93, 135), (123, 0, 94, 104),
    (6520, 0, 95, 133), (40, 0, 96, 100), (4298, 0, 97, 129),
    (13, 0, 82, 98), (2909, 0, 99, 127), (52, 0, 76, 72),
    (1930, 0, 101, 125), (160, 0, 70, 102), (1295, 0, 103, 123),
    (279, 0, 66, 60), (856, 0, 105, 121), (490, 0, 106, 110),
    (564, 0, 107, 119), (324, 0, 66, 108), (371, 0, 109, 117),
    (564, 0, 60, 54), (245, 0, 111, 115), (851, 0, 56, 48),
    (161, 0, 69, 113), (1477, 0, 114, 134), (282, 0, 65, 59),
    (975, 0, 116, 132), (426, 0, 61, 55), (645, 0, 118, 130),
    (646, 0, 57, 51), (427, 0, 120, 128), (979, 0, 53, 47),
    (282, 0, 122, 126), (1477, 0, 49, 41), (186, 0, 124, 62),
    (2221, 0, 43, 37), (122, 0, 72, 66), (3276, 0, 39, 31),
    (491, 0, 60, 54), (4866, 0, 33, 25), (742, 0, 56, 50),
    (7041, 0, 29, 131), (1118, 0, 52, 46), (9455, 0, 23, 17),
    (1680, 0, 48, 40), (10341, 0, 23, 15), (2526, 0, 42, 136),
    (14727, 0, 137, 7), (3528, 0, 38, 32), (11417, 0, 21, 139),
    (4298, 0, 140, 172), (15199, 0, 15, 9), (2909, 0, 142, 170),
    (22165, 0, 9, 85), (1930, 0, 144, 168), (32768, 0, 141, 248),
    (1295, 0, 146, 166), (9454, 0, 147, 247), (856, 0, 148, 164),
    (3376, 0, 149, 197), (564, 0, 150, 162), (1153, 0, 151, 95),
    (371, 0, 152, 160), (378, 0, 153, 173), (245, 0, 154, 158),
    (123, 0, 155, 165), (161, 0, 70, 156), (40, 0, 157, 161),
    (282, 0, 66, 60), (13, 0, 81, 159), (426, 0, 62, 56),
    (52, 0, 75, 71), (646, 0, 58, 52), (160, 0, 69, 163),
    (979, 0, 54, 48), (279, 0, 65, 59), (1477, 0, 50, 42),
    (490, 0, 167, 171), (2221, 0, 44, 38), (324, 0, 65, 169),
    (3276, 0, 40, 32), (564, 0, 59, 53), (4866, 0, 34, 26),
    (851, 0, 55, 47), (7041, 0, 30, 174), (1477, 0, 175, 193),
    (9455, 0, 24, 18), (975, 0, 177, 191), (11124, 0, 178, 222),
    (645, 0, 179, 189), (8221, 0, 180, 218), (427, 0, 181, 187),
    (5909, 0, 182, 216), (282, 0, 183, 185), (4023, 0, 184, 214),
    (186, 0, 69, 61), (2663, 0, 186, 212), (491, 0, 59, 53),
    (1767, 0, 188, 210), (742, 0, 55, 49), (1174, 0, 190, 208),
    (1118, 0, 51, 45), (781, 0, 192, 206), (1680, 0, 47, 39),
    (518, 0, 194, 204), (2526, 0, 41, 195), (341, 0, 196, 202),
    (3528, 0, 37, 31), (225, 0, 198, 200), (11124, 0, 199, 243),
    (148, 0, 72, 64), (8221, 0, 201, 239), (392, 0, 62, 56),
    (5909, 0, 203, 237), (594, 0, 58, 52), (4023, 0, 205, 235),
    (899, 0, 54, 48), (2663, 0, 207, 233), (1351, 0, 50, 44),
    (1767, 0, 209, 231), (2018, 0, 46, 38), (1174, 0, 211, 229),
    (3008, 0, 40, 34), (781, 0, 213, 227), (4472, 0, 36, 28),
    (518, 0, 215, 225), (6618, 0, 30, 22), (341, 0, 217, 223),
    (9455, 0, 26, 16), (225, 0, 219, 221), (12814, 0, 20, 220),
    (148, 0, 71, 63), (17194, 0, 14, 8), (392, 0, 61, 55),
    (17533, 0, 14, 224), (594, 0, 57, 51), (24270, 0, 8, 2),
    (899, 0, 53, 47), (32768, 0, 228, 87), (1351, 0, 49, 43),
    (18458, 0, 230, 246), (2018, 0, 45, 37), (13689, 0, 232, 244),
    (3008, 0, 39, 33), (9455, 0, 234, 238), (4472, 0, 35, 27),
    (6520, 0, 138, 236), (6618, 0, 29, 21), (10341, 0, 24, 16),
    (9455, 0, 25, 15), (14727, 0, 240, 8), (12814, 0, 19, 241),
    (11417, 0, 22, 242), (17194, 0, 13, 7), (15199, 0, 16, 10),
    (17533, 0, 13, 245), (22165, 0, 10, 2), (24270, 0, 7, 1),
    (32768, 0, 244, 83), (32768, 0, 249, 250), (22165, 0, 10, 2),
    (18458, 0, 89, 143), (18458, 0, 230, 246),
]
assert len(ZP_TABLE) == 251

MAX_DIMENSION = 16384
MAX_PIXELS = 32 * 1024 * 1024
MAX_CHUNKS = 64
MAX_TOTAL_SLICES = 1000
MAX_OVERRUN_BITS = 64  # padding bits read past a non-empty chunk's data

# Band -> (first bucket, last bucket); a bucket is 16 coefficients,
# a block is 64 buckets / 1024 coefficients (spec Table 2).
BAND_BUCKETS = [(0, 0), (1, 1), (2, 2), (3, 3), (4, 7),
                (8, 11), (12, 15), (16, 31), (32, 47), (48, 63)]
# Initial step sizes by step-table index (spec Table 4).  Coefficients
# are fixed point with 6 fractional bits.
STEP_INIT = [0x4000, 0x8000, 0x8000, 0x10000, 0x10000, 0x10000,
             0x20000, 0x20000, 0x20000, 0x40000, 0x40000, 0x40000,
             0x80000, 0x40000, 0x40000, 0x80000]
# Step-table indices halved at the end of each band's slice (Table 5).
BAND_STEPS = [list(range(7)), [7], [8], [9], [10],
              [11], [12], [13], [14], [15]]


def step_index(coef):
    """Coefficient index -> step-table index (spec Table 3)."""
    if coef < 4:
        return coef
    if coef < 8:
        return 4
    if coef < 12:
        return 5
    if coef < 16:
        return 6
    if coef < 32:
        return 7
    if coef < 48:
        return 8
    if coef < 64:
        return 9
    if coef < 128:
        return 10
    if coef < 192:
        return 11
    if coef < 256:
        return 12
    if coef < 512:
        return 13
    if coef < 768:
        return 14
    return 15


class IW44Error(Exception):
    pass


class ZPDecoder:
    """Z'-coder for one chunk's data (contexts live in the component)."""

    def __init__(self, data):
        self.data = data
        self.pos = 2  # next byte index; first two bytes seed C
        self.bitpos = 0
        self.a = 0
        hi = data[0] if len(data) > 0 else 0xFF
        lo = data[1] if len(data) > 1 else 0xFF
        self.c = (hi << 8) | lo
        self.overrun = 0  # bits read past the end (spec padding: 1)

    def _next_bit(self):
        if self.pos >= len(self.data):
            self.overrun += 1
            return 1
        bit = (self.data[self.pos] >> (7 - self.bitpos)) & 1
        self.bitpos += 1
        if self.bitpos == 8:
            self.bitpos = 0
            self.pos += 1
        return bit

    def _renorm(self):
        while self.a >= 0x8000:
            self.a = (self.a << 1) - 0x10000
            self.c = (self.c << 1) - 0x10000 + self._next_bit()

    def decode(self, ctx, i):
        k = ctx[i]
        delta, theta, mu, lam = ZP_TABLE[k]
        z = self.a + delta
        d = 0x6000 + ((z + self.a) >> 2)
        if z > d:
            z = d
        if self.c >= z:  # MPS (errata: >=, and both transition tests)
            bit = k & 1
            if self.a >= theta and z >= 0x8000:
                ctx[i] = mu
            self.a = z
        else:  # LPS
            bit = 1 - (k & 1)
            self.a = self.a + 0x10000 - z
            self.c = self.c + 0x10000 - z
            ctx[i] = lam
        self._renorm()
        return bit

    def decode_passthru(self):
        z = 0x8000 + ((3 * self.a) >> 3)  # IW44: 3A/8 (BZZ uses A/2)
        if self.c >= z:
            bit = 0
            self.a = z
        else:
            bit = 1
            self.a = self.a + 0x10000 - z
            self.c = self.c + 0x10000 - z
        self._renorm()
        return bit


class Component:
    """One color component: coefficient blocks, steps, contexts, band."""

    def __init__(self, width, height):
        self.width = width
        self.height = height
        self.blocks_x = (width + 31) // 32
        self.blocks_y = (height + 31) // 32
        # Blocks ordered bottom row first, left to right (spec 10.4.1).
        self.blocks = [[0] * 1024
                       for _ in range(self.blocks_x * self.blocks_y)]
        self.steps = list(STEP_INIT)
        # 98 contexts: 0 decode-buckets, 1..80 decode-coefficients
        # (band*8 + blockband_active*4 + parent_count), 81..96 activate
        # (bucket_active*8 + min(7, potential_left)), 97 refine.
        self.ctx = [0] * 98
        self.band = 0

    def decode_band(self, zp):
        band = self.band
        first_bucket, last_bucket = BAND_BUCKETS[band]
        buckets = range(first_bucket, last_bucket + 1)
        for coeffs in self.blocks:
            coef_active = {}
            coef_potential = {}
            bucket_active = {}
            bucket_potential = {}
            for b in buckets:
                ba = bp = False
                for j in range(16):
                    ci = b * 16 + j
                    s = self.steps[step_index(ci)]
                    act = 0 < s < 0x8000 and coeffs[ci] != 0
                    pot = 0 < s < 0x8000 and coeffs[ci] == 0
                    coef_active[ci] = act
                    coef_potential[ci] = pot
                    ba = ba or act
                    bp = bp or pot
                bucket_active[b] = ba
                bucket_potential[b] = bp
            band_active = any(bucket_active.values())
            band_potential = any(bucket_potential.values())

            # Pass 1: decode-buckets decision (16-bucket bands only,
            # and only when nothing is active yet but something could be).
            skip = False
            if len(buckets) >= 16 and not band_active and band_potential:
                skip = zp.decode(self.ctx, 0) == 0

            if not skip:
                # Pass 2: per-bucket decode-coefficients decision.
                coef_decoding = {}
                for b in buckets:
                    if not bucket_potential[b]:
                        coef_decoding[b] = False
                        continue
                    if band == 0:
                        parent = 0
                    else:
                        t = b * 4
                        parent = min(3, sum(1 for ci in range(t, t + 4)
                                            if coeffs[ci] != 0))
                    ctxi = 1 + band * 8 + (4 if band_active else 0) + parent
                    coef_decoding[b] = zp.decode(self.ctx, ctxi) == 1
                # Pass 3: activate potential coefficients (+ sign).
                for b in buckets:
                    if not coef_decoding[b]:
                        continue
                    potential_left = sum(
                        1 for j in range(16) if coef_potential[b * 16 + j])
                    base = 81 + (8 if bucket_active[b] else 0)
                    for j in range(16):
                        ci = b * 16 + j
                        if not coef_potential[ci]:
                            continue
                        if zp.decode(self.ctx,
                                     base + min(7, potential_left)) == 1:
                            sign = -1 if zp.decode_passthru() == 1 else 1
                            s = self.steps[step_index(ci)]
                            coeffs[ci] = sign * ((11 * s) // 8)
                            potential_left = 0
                        if potential_left > 0:
                            potential_left -= 1
            # Pass 4: refine previously active coefficients.
            for b in buckets:
                for j in range(16):
                    ci = b * 16 + j
                    if not coef_active[ci]:
                        continue
                    s = self.steps[step_index(ci)]
                    v = coeffs[ci]
                    if abs(v) <= 3 * s:
                        bit = zp.decode(self.ctx, 97)
                    else:
                        bit = zp.decode_passthru()
                    mag = (abs(v) & ~(2 * s - 1)) + \
                        ((3 * s) // 2 if bit else s // 2)
                    coeffs[ci] = mag if v > 0 else -mag
        for si in BAND_STEPS[band]:
            self.steps[si] //= 2
        self.band = (band + 1) % 10


def _wrap16(v):
    return ((v + 32768) & 0xFFFF) - 32768


def _transform1d(c, is_row):
    """One lifting+prediction pass over a strided row/column sequence."""
    kmax = len(c) - 1
    if kmax < 1:
        return c
    c = list(c)
    orig = list(c)
    for k in range(0, kmax + 1, 2):  # lifting (update) on even samples
        def tap(j):
            if 0 <= j <= kmax:
                return orig[j]
            # Row-end extrapolation errata (rows of 4..7 samples only).
            if is_row and j > kmax and j <= 7 and 4 <= kmax + 1 <= 7:
                last_odd = kmax if kmax % 2 == 1 else kmax - 1
                if last_odd >= 0:
                    return orig[last_odd]
            return 0
        c[k] = _wrap16(orig[k] - ((9 * (tap(k - 1) + tap(k + 1))
                                   - (tap(k - 3) + tap(k + 3)) + 16) // 32))
    for k in range(1, kmax + 1, 2):  # prediction on odd samples
        if k - 3 >= 0 and k + 3 <= kmax:
            c[k] = _wrap16(c[k] + ((9 * (c[k - 1] + c[k + 1])
                                    - (c[k - 3] + c[k + 3]) + 8) // 16))
        elif k + 1 <= kmax:
            c[k] = _wrap16(c[k] + ((c[k - 1] + c[k + 1] + 1) // 2))
        else:
            c[k] = _wrap16(c[k] + c[k - 1])
    return c


def _inverse(comp):
    """Reorder coefficients and run the inverse wavelet transform.

    Returns rows indexed from the bottom (spec coordinate system).
    Coefficients mapping outside the image are coded but unused.
    """
    w, h = comp.width, comp.height
    a = [[0] * w for _ in range(h)]
    for by in range(comp.blocks_y):
        for bx in range(comp.blocks_x):
            coeffs = comp.blocks[by * comp.blocks_x + bx]
            for i, v in enumerate(coeffs):
                row = ((((i >> 1) & 1) << 4) | (((i >> 3) & 1) << 3)
                       | (((i >> 5) & 1) << 2) | (((i >> 7) & 1) << 1)
                       | ((i >> 9) & 1))
                col = (((i & 1) << 4) | (((i >> 2) & 1) << 3)
                       | (((i >> 4) & 1) << 2) | (((i >> 6) & 1) << 1)
                       | ((i >> 8) & 1))
                x, y = bx * 32 + col, by * 32 + row
                if x < w and y < h:
                    a[y][x] = v
    s = 16
    while s >= 1:
        for x in range(0, w, s):  # columns first, then rows (10.6.4)
            seq = _transform1d([a[y][x] for y in range(0, h, s)], False)
            for k, y in enumerate(range(0, h, s)):
                a[y][x] = seq[k]
        for y in range(0, h, s):
            seq = _transform1d([a[y][x] for x in range(0, w, s)], True)
            for k, x in enumerate(range(0, w, s)):
                a[y][x] = seq[k]
        s //= 2
    return a


def _reduce(v):
    """Fixed point (6 fractional bits) -> clamped -128..127."""
    return max(-128, min(127, (v + 32) // 64))


def decode_chunks(chunks):
    """Decode one IW44 layer from its BG44/FG44 chunk payloads in order.

    Returns (width, height, is_color, pixels); pixels are row-major
    from the top row, RGB triples for color, one byte for grayscale.
    Partial chunk/slice sets decode at their progressive precision.
    """
    if not chunks:
        raise IW44Error("no IW44 chunks")
    if len(chunks) > MAX_CHUNKS:
        raise IW44Error("too many IW44 chunks")
    first = chunks[0]
    if len(first) < 9:
        raise IW44Error("first IW44 chunk shorter than its 9-byte header")
    if first[0] != 0:
        raise IW44Error("first IW44 chunk serial is not 0")
    if (first[2] & 0x7F) != 1:
        raise IW44Error(f"unsupported IW44 major version {first[2] & 0x7F}")
    is_gray = bool(first[2] & 0x80)
    width = (first[4] << 8) | first[5]
    height = (first[6] << 8) | first[7]
    if width == 0 or height == 0:
        raise IW44Error("IW44 image has a zero dimension")
    if width > MAX_DIMENSION or height > MAX_DIMENSION \
            or width * height > MAX_PIXELS:
        raise IW44Error(f"IW44 image {width}x{height} exceeds size limit")
    delay = first[8] & 0x7F
    half_chroma = (not is_gray) and not (first[8] & 0x80)
    comps = [Component(width, height)] if is_gray else \
        [Component(width, height) for _ in range(3)]
    total_slices = 0
    for index, chunk in enumerate(chunks):
        if len(chunk) < 2:
            raise IW44Error("IW44 chunk shorter than its 2-byte header")
        if chunk[0] != (index & 0xFF):
            raise IW44Error(
                f"IW44 chunk serial {chunk[0]} out of order at {index}")
        slices = chunk[1]
        total_slices += slices
        if total_slices > MAX_TOTAL_SLICES:
            raise IW44Error("IW44 slice count exceeds limit")
        if slices == 0:
            continue
        data = chunk[9:] if index == 0 else chunk[2:]
        zp = ZPDecoder(data)
        for _ in range(slices):
            comps[0].decode_band(zp)
            if not is_gray and delay == 0:
                comps[1].decode_band(zp)
                comps[2].decode_band(zp)
            if delay > 0:
                delay -= 1
        if data and zp.overrun > MAX_OVERRUN_BITS:
            raise IW44Error("IW44 chunk data truncated")
    planes = [_inverse(c) for c in comps]
    out = bytearray()
    for yy in range(height):
        y = height - 1 - yy  # output top row first
        for x in range(width):
            if is_gray:
                out.append(127 - _reduce(planes[0][y][x]))
            else:
                lum = _reduce(planes[0][y][x]) + 128
                cx, cy = (x & ~1, y & ~1) if half_chroma else (x, y)
                cb = _reduce(planes[1][cy][cx])
                cr = _reduce(planes[2][cy][cx])
                r = lum + cr + cr // 2
                g = lum - cb // 4 - (3 * cr) // 4
                b = lum + 2 * cb - cb // 4
                out += bytes((max(0, min(255, r)),
                              max(0, min(255, g)),
                              max(0, min(255, b))))
    return width, height, not is_gray, bytes(out)


def _extract_layer(data):
    """First BG44 (else FG44) layer's chunk payloads from a DjVu file."""
    if data[:4] != b"AT&T":
        raise IW44Error("not a DjVu file (missing AT&T magic)")
    found = {"BG44": [], "FG44": []}

    def walk(pos, end):
        while pos + 8 <= end:
            cid = data[pos:pos + 4].decode("latin1")
            length = struct.unpack(">I", data[pos + 4:pos + 8])[0]
            body = data[pos + 8:pos + 8 + length]
            if len(body) < length:
                raise IW44Error("truncated IFF chunk")
            if cid == "FORM":
                walk(pos + 12, pos + 8 + length)
            elif cid in found:
                found[cid].append(body)
            pos += 8 + length + (length & 1)

    walk(4, len(data))
    return found["BG44"] or found["FG44"]


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    with open(sys.argv[1], "rb") as fh:
        raw = fh.read()
    try:
        chunks = _extract_layer(raw)
        if not chunks:
            raise IW44Error("no BG44/FG44 layer in file")
        width, height, is_color, pixels = decode_chunks(chunks)
    except IW44Error as exc:
        print(f"iw44_reference: {exc}", file=sys.stderr)
        sys.exit(1)
    magic = b"P6" if is_color else b"P5"
    with open(sys.argv[2], "wb") as fh:
        fh.write(magic + f"\n{width} {height}\n255\n".encode() + pixels)
