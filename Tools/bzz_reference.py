#!/usr/bin/env python3
"""BZZ (DjVu TXTz) reference decoder -- VERIFICATION ONLY, not shipped in the app.

Independent implementation from the DjVu v3 specification (LizardTech, Nov 2005)
Appendix 3 (Z'-coder, Table 9) and Appendix 4 (BZZ), with the publicly
documented spec errata applied:
  * MPS is decoded when C >= Z (spec Figure 1 says C > Z).
  * An MPS updates the context state only when A >= theta AND the new
    interval needs renormalizing (Z >= 0x8000).
  * Pass-through split point is 0x8000 + A/2 (spec Figure 2 says 3A/8;
    that variant belongs to IW44).
  * MTF rotation applies to every index; freq[k] (spec prints freq[j]);
    frequency overflow shifts right by 24.
  * Table 9 misprints/transcription errors corrected cell-by-cell against
    black-box oracle samples (states 97/151/163/191/195 delta, states
    191/192 mu, state 191 lambda (IW44 oracle, wave 5); state 123 delta printed "0x0SAD" read as 0x08AD).
No DjVuLibre code was copied; DjVuLibre tools are used only as a black-box
oracle (bzz -e/-d, djvutxt) to validate this decoder byte-for-byte.

Usage: bzz_reference.py input.bzz output.bin
"""

import sys

# Table 9: (delta, theta, mu_next_on_mps, lambda_next_on_lps) for states 0..250.
ZP_TABLE = [
    (0x8000, 0x0000, 84, 145), (0x8000, 0x0000, 3, 4), (0x8000, 0x0000, 4, 3),
    (0x6BBD, 0x10A5, 5, 1), (0x6BBD, 0x10A5, 6, 2), (0x5D45, 0x1F28, 7, 3),
    (0x5D45, 0x1F28, 8, 4), (0x51B9, 0x2BD3, 9, 5), (0x51B9, 0x2BD3, 10, 6),
    (0x4813, 0x36E3, 11, 7), (0x4813, 0x36E3, 12, 8), (0x3FD5, 0x408C, 13, 9),
    (0x3FD5, 0x408C, 14, 10), (0x38B1, 0x48FD, 15, 11), (0x38B1, 0x48FD, 16, 12),
    (0x3275, 0x505D, 17, 13), (0x3275, 0x505D, 18, 14), (0x2CFD, 0x56D0, 19, 15),
    (0x2CFD, 0x56D0, 20, 16), (0x2825, 0x5C71, 21, 17), (0x2825, 0x5C71, 22, 18),
    (0x23AB, 0x615B, 23, 19), (0x23AB, 0x615B, 24, 20), (0x1F87, 0x65A5, 25, 21),
    (0x1F87, 0x65A5, 26, 22), (0x1BBB, 0x6962, 27, 23), (0x1BBB, 0x6962, 28, 24),
    (0x1845, 0x6CA2, 29, 25), (0x1845, 0x6CA2, 30, 26), (0x1523, 0x6F74, 31, 27),
    (0x1523, 0x6F74, 32, 28), (0x1253, 0x71E6, 33, 29), (0x1253, 0x71E6, 34, 30),
    (0x0FCF, 0x7404, 35, 31), (0x0FCF, 0x7404, 36, 32), (0x0D95, 0x75D6, 37, 33),
    (0x0D95, 0x75D6, 38, 34), (0x0B9D, 0x7768, 39, 35), (0x0B9D, 0x7768, 40, 36),
    (0x09E3, 0x78C2, 41, 37), (0x09E3, 0x78C2, 42, 38), (0x0861, 0x79EA, 43, 39),
    (0x0861, 0x79EA, 44, 40), (0x0711, 0x7AE7, 45, 41), (0x0711, 0x7AE7, 46, 42),
    (0x05F1, 0x7BBE, 47, 43), (0x05F1, 0x7BBE, 48, 44), (0x04F9, 0x7C75, 49, 45),
    (0x04F9, 0x7C75, 50, 46), (0x0425, 0x7D0F, 51, 47), (0x0425, 0x7D0F, 52, 48),
    (0x0371, 0x7D91, 53, 49), (0x0371, 0x7D91, 54, 50), (0x02D9, 0x7DFE, 55, 51),
    (0x02D9, 0x7DFE, 56, 52), (0x0259, 0x7E5A, 57, 53), (0x0259, 0x7E5A, 58, 54),
    (0x01ED, 0x7EA6, 59, 55), (0x01ED, 0x7EA6, 60, 56), (0x0193, 0x7EE6, 61, 57),
    (0x0193, 0x7EE6, 62, 58), (0x0149, 0x7F1A, 63, 59), (0x0149, 0x7F1A, 64, 60),
    (0x010B, 0x7F45, 65, 61), (0x010B, 0x7F45, 66, 62), (0x00D5, 0x7F6B, 67, 63),
    (0x00D5, 0x7F6B, 68, 64), (0x00A5, 0x7F8D, 69, 65), (0x00A5, 0x7F8D, 70, 66),
    (0x007B, 0x7FAA, 71, 67), (0x007B, 0x7FAA, 72, 68), (0x0057, 0x7FC3, 73, 69),
    (0x0057, 0x7FC3, 74, 70), (0x003B, 0x7FD7, 75, 71), (0x003B, 0x7FD7, 76, 72),
    (0x0023, 0x7FE7, 77, 73), (0x0023, 0x7FE7, 78, 74), (0x0013, 0x7FF2, 79, 75),
    (0x0013, 0x7FF2, 80, 76), (0x0007, 0x7FFA, 81, 77), (0x0007, 0x7FFA, 82, 78),
    (0x0001, 0x7FFF, 81, 79), (0x0001, 0x7FFF, 82, 80),
    # 83..
    (0x5695, 0, 9, 85), (0x24EE, 0, 86, 226), (0x8000, 0, 5, 6),
    (0x0D30, 0, 88, 176), (0x481A, 0, 89, 143), (0x0481, 0, 90, 138),
    (0x3579, 0, 91, 141), (0x017A, 0, 92, 112), (0x24EF, 0, 93, 135),
    (0x007B, 0, 94, 104), (0x1978, 0, 95, 133), (0x0028, 0, 96, 100),
    (0x10CA, 0, 97, 129), (0x000D, 0, 82, 98), (0x0B5D, 0, 99, 127),
    (0x0034, 0, 76, 72), (0x078A, 0, 101, 125), (0x00A0, 0, 70, 102),
    (0x050F, 0, 103, 123), (0x0117, 0, 66, 60), (0x0358, 0, 105, 121),
    (0x01EA, 0, 106, 110), (0x0234, 0, 107, 119), (0x0144, 0, 66, 108),
    (0x0173, 0, 109, 117), (0x0234, 0, 60, 54), (0x00F5, 0, 111, 115),
    (0x0353, 0, 56, 48), (0x00A1, 0, 69, 113), (0x05C5, 0, 114, 134),
    (0x011A, 0, 65, 59), (0x03CF, 0, 116, 132), (0x01AA, 0, 61, 55),
    (0x0285, 0, 118, 130), (0x0286, 0, 57, 51), (0x01AB, 0, 120, 128),
    (0x03D3, 0, 53, 47), (0x011A, 0, 122, 126), (0x05C5, 0, 49, 41),
    (0x00BA, 0, 124, 62), (0x08AD, 0, 43, 37), (0x007A, 0, 72, 66),
    (0x0CCC, 0, 39, 31), (0x01EB, 0, 60, 54), (0x1302, 0, 33, 25),
    (0x02E6, 0, 56, 50), (0x1B81, 0, 29, 131), (0x045E, 0, 52, 46),
    (0x24EF, 0, 23, 17), (0x0690, 0, 48, 40), (0x2865, 0, 23, 15),
    (0x09DE, 0, 42, 136), (0x3987, 0, 137, 7), (0x0DC8, 0, 38, 32),
    (0x2C99, 0, 21, 139), (0x10CA, 0, 140, 172), (0x3B5F, 0, 15, 9),
    (0x0B5D, 0, 142, 170), (0x5695, 0, 9, 85), (0x078A, 0, 144, 168),
    (0x8000, 0, 141, 248), (0x050F, 0, 146, 166), (0x24EE, 0, 147, 247),
    (0x0358, 0, 148, 164), (0x0D30, 0, 149, 197), (0x0234, 0, 150, 162),
    (0x0481, 0, 151, 95), (0x0173, 0, 152, 160), (0x017A, 0, 153, 173),
    (0x00F5, 0, 154, 158), (0x007B, 0, 155, 165), (0x00A1, 0, 70, 156),
    (0x0028, 0, 157, 161), (0x011A, 0, 66, 60), (0x000D, 0, 81, 159),
    (0x01AA, 0, 62, 56), (0x0034, 0, 75, 71), (0x0286, 0, 58, 52),
    (0x00A0, 0, 69, 163), (0x03D3, 0, 54, 48), (0x0117, 0, 65, 59),
    (0x05C5, 0, 50, 42), (0x01EA, 0, 167, 171), (0x08AD, 0, 44, 38),
    (0x0144, 0, 65, 169), (0x0CCC, 0, 40, 32), (0x0234, 0, 59, 53),
    (0x1302, 0, 34, 26), (0x0353, 0, 55, 47), (0x1B81, 0, 30, 174),
    (0x05C5, 0, 175, 193), (0x24EF, 0, 24, 18), (0x03CF, 0, 177, 191),
    (0x2B74, 0, 178, 222), (0x0285, 0, 179, 189), (0x201D, 0, 180, 218),
    (0x01AB, 0, 181, 187), (0x1715, 0, 182, 216), (0x011A, 0, 183, 185),
    (0x0FB7, 0, 184, 214), (0x00BA, 0, 69, 61), (0x0A67, 0, 186, 212),
    (0x01EB, 0, 59, 53), (0x06E7, 0, 188, 210), (0x02E6, 0, 55, 49),
    (0x0496, 0, 190, 208), (0x045E, 0, 51, 45), (0x030D, 0, 192, 206),
    (0x0690, 0, 47, 39), (0x0206, 0, 194, 204), (0x09DE, 0, 41, 195),
    (0x0155, 0, 196, 202), (0x0DC8, 0, 37, 31), (0x00E1, 0, 198, 200),
    (0x2B74, 0, 199, 243), (0x0094, 0, 72, 64), (0x201D, 0, 201, 239),
    (0x0188, 0, 62, 56), (0x1715, 0, 203, 237), (0x0252, 0, 58, 52),
    (0x0FB7, 0, 205, 235), (0x0383, 0, 54, 48), (0x0A67, 0, 207, 233),
    (0x0547, 0, 50, 44), (0x06E7, 0, 209, 231), (0x07E2, 0, 46, 38),
    (0x0496, 0, 211, 229), (0x0BC0, 0, 40, 34), (0x030D, 0, 213, 227),
    (0x1178, 0, 36, 28), (0x0206, 0, 215, 225), (0x19DA, 0, 30, 22),
    (0x0155, 0, 217, 223), (0x24EF, 0, 26, 16), (0x00E1, 0, 219, 221),
    (0x320E, 0, 20, 220), (0x0094, 0, 71, 63), (0x432A, 0, 14, 8),
    (0x0188, 0, 61, 55), (0x447D, 0, 14, 224), (0x0252, 0, 57, 51),
    (0x5ECE, 0, 8, 2), (0x0383, 0, 53, 47), (0x8000, 0, 228, 87),
    (0x0547, 0, 49, 43), (0x481A, 0, 230, 246), (0x07E2, 0, 45, 37),
    (0x3579, 0, 232, 244), (0x0BC0, 0, 39, 33), (0x24EF, 0, 234, 238),
    (0x1178, 0, 35, 27), (0x1978, 0, 138, 236), (0x19DA, 0, 29, 21),
    (0x2865, 0, 24, 16), (0x24EF, 0, 25, 15), (0x3987, 0, 240, 8),
    (0x320E, 0, 19, 241), (0x2C99, 0, 22, 242), (0x432A, 0, 13, 7),
    (0x3B5F, 0, 16, 10), (0x447D, 0, 13, 245), (0x5695, 0, 10, 2),
    (0x5ECE, 0, 7, 1), (0x8000, 0, 244, 83), (0x8000, 0, 249, 250),
    (0x5695, 0, 10, 2), (0x481A, 0, 89, 143), (0x481A, 0, 230, 246),
]
assert len(ZP_TABLE) == 251, len(ZP_TABLE)

MAX_BLOCK = 4 * 1024 * 1024 + 1  # blocksize includes EOB symbol
MAX_TOTAL = 64 * 1024 * 1024


class BZZError(Exception):
    pass


class ZPDecoder:
    def __init__(self, data: bytes):
        if len(data) < 2:
            raise BZZError("BZZ stream too short")
        self.data = data
        self.pos = 2          # next byte index
        self.bitbuf = 0       # bits of current byte already consumed count via mask
        self.bitpos = 0       # 0..7, bits taken MSB first from data[pos]
        self.a = 0
        self.c = (data[0] << 8) | data[1]
        self.overrun = 0      # bits read past end (assumed 1 per spec)

    def _next_bit(self) -> int:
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

    def decode(self, ctx: list, i: int) -> int:
        k = ctx[i]
        delta, theta, mu, lam = ZP_TABLE[k]
        z = self.a + delta
        d = 0x6000 + ((z + self.a) >> 2)
        if z > d:
            z = d
        if self.c >= z:  # MPS (errata: >= not >)
            b = k & 1
            if self.a >= theta and z >= 0x8000:  # errata: both conditions
                ctx[i] = mu
            self.a = z
        else:  # LPS
            b = 1 - (k & 1)
            self.a = self.a + 0x10000 - z
            self.c = self.c + 0x10000 - z
            ctx[i] = lam
        self._renorm()
        return b

    def decode_passthru(self) -> int:
        z = 0x8000 + (self.a >> 1)  # errata: A/2, not 3A/8
        if self.c >= z:
            b = 0
            self.a = z
        else:
            b = 1
            self.a = self.a + 0x10000 - z
            self.c = self.c + 0x10000 - z
        self._renorm()
        return b

    def decode_raw(self, bits: int) -> int:
        n = 1
        while n < (1 << bits):
            n = (n << 1) + self.decode_passthru()
        return n - (1 << bits)

    def decode_bin(self, ctx: list, offset: int, bits: int) -> int:
        n = 1
        while n < (1 << bits):
            n = (n << 1) + self.decode(ctx, offset + n - 1)
        return n - (1 << bits)


def _decode_block(zp: ZPDecoder, ctx: list, blocksize: int) -> bytes:
    fshift = 0
    if zp.decode_passthru():
        fshift = 2 if zp.decode_passthru() else 1
    mtf = list(range(256))
    freq = [0, 0, 0, 0]
    fadd = 4
    mtfno = 3
    markerpos = -1
    data = bytearray(blocksize)
    for i in range(blocksize):
        ctxid = mtfno if mtfno <= 1 else 2
        if zp.decode(ctx, ctxid):
            mtfno = 0
        elif zp.decode(ctx, ctxid + 3):
            mtfno = 1
        elif zp.decode(ctx, 6):
            mtfno = 2 + zp.decode_bin(ctx, 7, 1)
        elif zp.decode(ctx, 8):
            mtfno = 4 + zp.decode_bin(ctx, 9, 2)
        elif zp.decode(ctx, 12):
            mtfno = 8 + zp.decode_bin(ctx, 13, 3)
        elif zp.decode(ctx, 20):
            mtfno = 16 + zp.decode_bin(ctx, 21, 4)
        elif zp.decode(ctx, 36):
            mtfno = 32 + zp.decode_bin(ctx, 37, 5)
        elif zp.decode(ctx, 68):
            mtfno = 64 + zp.decode_bin(ctx, 69, 6)
        elif zp.decode(ctx, 132):
            mtfno = 128 + zp.decode_bin(ctx, 133, 7)
        else:
            mtfno = 256  # EOB
            data[i] = 0
            if markerpos >= 0:
                raise BZZError("duplicate EOB marker in BZZ block")
            markerpos = i
            continue
        sym = mtf[mtfno]
        data[i] = sym
        # frequency update + MTF rotation (spec Appendix 4 pseudo-code)
        fadd = fadd + (fadd >> fshift)
        if fadd > 0x10000000:
            fadd >>= 24
            freq = [f >> 24 for f in freq]
        fc = fadd + freq[mtfno] if mtfno < 4 else fadd
        k = mtfno
        while k > 3:
            mtf[k] = mtf[k - 1]
            k -= 1
        while k > 0 and fc >= freq[k - 1]:
            mtf[k] = mtf[k - 1]
            freq[k] = freq[k - 1]
            k -= 1
        mtf[k] = sym
        freq[k] = fc
    if markerpos < 0:
        raise BZZError("BZZ block has no EOB marker (corrupt or truncated)")
    # inverse BWT (spec pseudo-code)
    posc = bytes(data)
    count = [0] * 256
    posn = [0] * blocksize
    for i in range(blocksize):
        sym = posc[i]
        if i == markerpos:
            posn[i] = 0  # EOB occupies sorted position 0, not counted in count[0]
        else:
            posn[i] = count[sym]
            count[sym] += 1
    last = 1
    for i in range(256):
        n = count[i]
        count[i] = last
        last += n
    if last != blocksize:
        raise BZZError("BZZ inverse BWT count mismatch")
    out = bytearray(blocksize)
    k = 0
    last = blocksize - 1
    while last > 0:
        last -= 1
        out[last] = posc[k]
        k = count[posc[k]] + posn[k]
        if k >= blocksize:
            raise BZZError("BZZ inverse BWT thread out of range")
    if k != markerpos:
        raise BZZError("BZZ inverse BWT did not end at marker")
    return bytes(out[:blocksize - 1])


def bzz_decode(data: bytes) -> bytes:
    if len(data) == 0:
        return b""  # encoder emits a zero-length stream for empty input
    zp = ZPDecoder(data)
    ctx = [0] * 262  # contexts persist across blocks
    out = bytearray()
    while True:
        blocksize = zp.decode_raw(24)
        if blocksize == 0:
            break
        if blocksize > MAX_BLOCK:
            raise BZZError(f"BZZ block size {blocksize} exceeds limit")
        out += _decode_block(zp, ctx, blocksize)
        if len(out) > MAX_TOTAL:
            raise BZZError("BZZ output exceeds limit")
        if zp.overrun > 64:
            raise BZZError("BZZ stream truncated")
    return bytes(out)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    with open(sys.argv[1], "rb") as fh:
        raw = fh.read()
    try:
        result = bzz_decode(raw)
    except BZZError as exc:
        print(f"bzz_reference: {exc}", file=sys.stderr)
        sys.exit(1)
    with open(sys.argv[2], "wb") as fh:
        fh.write(result)
