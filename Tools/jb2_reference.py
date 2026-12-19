#!/usr/bin/env python3
"""JB2 (DjVu Sjbz/Djbz/FGbz) reference decoder -- VERIFICATION ONLY.

Independent implementation from the DjVu v3 specification (LizardTech,
Nov 2005) Appendix 2 (JB2 coding), section 8.3.10 (FGbz) and Appendix 3
(Z'-coder; state table and BZZ decoding reused from bzz_reference.py),
with the publicly documented spec errata applied:
  * Integer coding phase 2: a decoded 0 means the value IS in the range
    tested (spec 11.2.5.2 says 1).
  * The first text line is placed from column 0 (spec 11.5.8 implies
    column 1); column numbers are otherwise 1-based (pixel x = column-1),
    row numbers count from the bottom (pixel y = height - top row).
  * Decisions predetermined by the allowed integer range are not coded,
    but the integer tree is still descended through them (context node
    identity follows the full decision path).
No DjVuLibre code was copied; DjVuLibre tools are used only as a black-box
oracle (cjb2/cpaldjvu/djvumake/djvm produce samples, ddjvu renders them)
to validate this decoder pixel-for-pixel.  Streams exercising record types
the oracle encoder never emits (library-only, image-only, non-symbol,
comment, numcoder-reset, shared dictionary) were produced with a small
test encoder written for validation and rendered by ddjvu.

Coordinate conventions (same as the Swift port):
  * mask bits are row-major, row 0 is the top row, 1 = foreground;
  * a blit (symbol, x, y) places symbols[symbol] with its top-left pixel
    at (x, y) in mask coordinates (x/y may fall outside the mask);
  * symbols[0:library_count] is the symbol library (shared-dictionary
    symbols first, blank edges trimmed); image-only / non-symbol shapes
    are appended after the library in placement order, so blit.symbol is
    always a valid index into symbols;
  * foreground colors are 0xRRGGBB ints, one per blit, except that a
    single-color page returns a one-element list and an FGbz chunk
    without correspondence data returns None.

Usage: jb2_reference.py sjbz.bin out.pbm [djbz.bin]
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bzz_reference import ZP_TABLE, bzz_decode, BZZError  # noqa: E402

MAX_IMAGE_DIM = 65535
MAX_IMAGE_PIXELS = 64 * 1024 * 1024
MAX_SYMBOL_DIM = 65535
MAX_SYMBOL_PIXELS = 16 * 1024 * 1024
MAX_TOTAL_SYMBOL_PIXELS = 64 * 1024 * 1024
MAX_SYMBOLS = 100000
MAX_BLITS = 200000
MAX_RECORDS = 400000
MAX_OVERRUN_BITS = 128

# Integer contexts (spec Table 7; the spec text says 15, the table and
# section 11.4.10.1 ("the sixteenth") make 16).
(CTX_RECORD, CTX_IMAGE_SIZE, CTX_MATCH, CTX_SYM_WIDTH, CTX_SYM_HEIGHT,
 CTX_WIDTH_DIFF, CTX_HEIGHT_DIFF, CTX_COLUMN, CTX_ROW,
 CTX_SAME_LINE_COL, CTX_SAME_LINE_ROW, CTX_NEW_LINE_COL, CTX_NEW_LINE_ROW,
 CTX_COMMENT_LEN, CTX_COMMENT_OCTET, CTX_DICT_SIZE) = range(16)

DIRECT_TEMPLATE = [(-1, -2), (0, -2), (1, -2),
                   (-2, -1), (-1, -1), (0, -1), (1, -1), (2, -1),
                   (-2, 0), (-1, 0)]
REFINE_CURRENT_TEMPLATE = [(-1, -1), (0, -1), (1, -1), (-1, 0)]
REFINE_MATCH_TEMPLATE = [(0, -1), (-1, 0), (0, 0), (1, 0),
                         (-1, 1), (0, 1), (1, 1)]


class JB2Error(Exception):
    pass


class _ZPDecoder:
    """Z'-coder (Appendix 3 + errata, as in bzz_reference)."""

    def __init__(self, data):
        if len(data) < 2:
            raise JB2Error("JB2 stream too short")
        self.data = data
        self.pos = 2
        self.bitpos = 0
        self.a = 0
        self.c = (data[0] << 8) | data[1]
        self.overrun = 0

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

    def decode_state(self, state):
        delta, theta, mu, lam = ZP_TABLE[state]
        z = self.a + delta
        d = 0x6000 + ((z + self.a) >> 2)
        if z > d:
            z = d
        if self.c >= z:  # MPS (errata: >= not >)
            bit = state & 1
            new_state = mu if (self.a >= theta and z >= 0x8000) else state
            self.a = z
        else:  # LPS
            bit = 1 - (state & 1)
            self.a = self.a + 0x10000 - z
            self.c = self.c + 0x10000 - z
            new_state = lam
        while self.a >= 0x8000:
            self.a = (self.a << 1) - 0x10000
            self.c = (self.c << 1) - 0x10000 + self._next_bit()
        return bit, new_state

    def decode_ctx(self, ctx, i):
        bit, ctx[i] = self.decode_state(ctx[i])
        return bit


class _NumContext:
    """One integer context: a binary decision tree of Z' contexts.

    Nodes are keyed by the decision path: ('sign',) for phase 1,
    ('range', negative, k) for the phase-2 test of range k, and
    ('bits', negative, k, path) for phase-3 nodes under range k.
    """

    def __init__(self):
        self.nodes = {}

    def bit(self, zp, key):
        bit, state = zp.decode_state(self.nodes.get(key, 0))
        self.nodes[key] = state
        return bit

    def reset(self):
        self.nodes.clear()


def _trim(width, height, bits):
    """Trim blank edges; return (width, height, bits, dx, dy)."""
    rows = [y for y in range(height) if any(bits[y * width:(y + 1) * width])]
    if not rows:
        return 0, 0, [], 0, 0
    cols = [x for x in range(width)
            if any(bits[y * width + x] for y in range(height))]
    x0, x1, y0, y1 = cols[0], cols[-1], rows[0], rows[-1]
    out = [bits[y * width + x]
           for y in range(y0, y1 + 1) for x in range(x0, x1 + 1)]
    return x1 - x0 + 1, y1 - y0 + 1, out, x0, y0


class _JB2Stream:
    def __init__(self, data, dictionary, is_dictionary):
        self.zp = _ZPDecoder(data)
        self.num = [_NumContext() for _ in range(16)]
        self.direct_ctx = [0] * 1024
        self.refine_ctx = [0] * 2048
        self.offset_ctx = [0]
        self.refinement_flag_ctx = [0]
        self.is_dictionary = is_dictionary
        self.dictionary = dictionary  # list of symbols or None
        self.library = []
        self.extra_shapes = []
        self.blits = []  # (symbol index or ('extra', i), x, y)
        self.width = None
        self.height = None
        self.mask = None
        self.first = None  # (left column, bottom row, width, height)
        self.prev = None
        self.line_bottoms = []
        self.total_symbol_pixels = 0

    # -- integer coding (spec 11.2.5 + errata) --
    def decode_int(self, ctx_id, low, high):
        if low == high:
            return low
        ctx = self.num[ctx_id]
        zp = self.zp
        # Phase 1: sign (0 = negative, 1 = non-negative).
        if high < 0:
            negative = True
        elif low >= 0:
            negative = False
        else:
            negative = ctx.bit(zp, ('sign',)) == 0
        if negative:
            vlo, vhi = -min(high, -1) - 1, -low - 1
        else:
            vlo, vhi = max(low, 0), high
        # Phase 2: locate v in ranges 0, 1-2, 3-6, 7-14, ...
        # Errata: decoded 0 means v IS in the range tested.
        k = 0
        while True:
            rlo, rhi = (0, 0) if k == 0 else ((1 << k) - 1, (1 << (k + 1)) - 2)
            if rhi < vlo:
                k += 1
                continue
            if vlo >= rlo and vhi <= rhi:
                in_range = True
            else:
                in_range = ctx.bit(zp, ('range', negative, k)) == 0
            if in_range:
                vlo, vhi = max(vlo, rlo), min(vhi, rhi)
                break
            vlo = max(vlo, rhi + 1)
            k += 1
            if k > 24:
                raise JB2Error("JB2 integer out of range")
        # Phase 3: exact offset within the range, MSB first.
        if k == 0:
            v = 0
        else:
            lo, hi = vlo - rlo, vhi - rlo
            offset = 0
            path = ()
            for i in range(k - 1, -1, -1):
                block = 1 << i
                mid = ((lo >> (i + 1)) << (i + 1)) + block
                can0, can1 = lo < mid, hi >= mid
                if can0 and can1:
                    bit = ctx.bit(zp, ('bits', negative, k, path))
                else:
                    bit = 1 if can1 else 0
                path += (bit,)
                if bit:
                    offset |= block
                    lo = max(lo, mid)
                else:
                    hi = min(hi, mid - 1)
            v = rlo + offset
        return -v - 1 if negative else v

    # -- bitmaps --
    def _check_symbol_size(self, width, height):
        if width < 0 or height < 0 or width > MAX_SYMBOL_DIM \
                or height > MAX_SYMBOL_DIM \
                or width * height > MAX_SYMBOL_PIXELS:
            raise JB2Error(f"JB2 symbol size {width}x{height} out of bounds")
        self.total_symbol_pixels += width * height
        if self.total_symbol_pixels > MAX_TOTAL_SYMBOL_PIXELS:
            raise JB2Error("JB2 total symbol pixels exceed limit")

    def decode_bitmap_direct(self, width, height):
        self._check_symbol_size(width, height)
        bits = [0] * (width * height)
        for y in range(height):
            for x in range(width):
                ctx = 0
                for dx, dy in DIRECT_TEMPLATE:
                    ctx <<= 1
                    xx, yy = x + dx, y + dy
                    if 0 <= xx < width and 0 <= yy < height:
                        ctx |= bits[yy * width + xx]
                bits[y * width + x] = self.zp.decode_ctx(self.direct_ctx, ctx)
        return bits

    def decode_bitmap_refine(self, width, height, ref):
        self._check_symbol_size(width, height)
        ref_w, ref_h, ref_bits = ref
        # Align geometric centers: leftmost of two central columns,
        # lowermost of two central rows (spec 11.5.10).
        ox = (ref_w - 1) // 2 - (width - 1) // 2
        oy = ref_h // 2 - height // 2
        bits = [0] * (width * height)
        for y in range(height):
            for x in range(width):
                ctx = 0
                for dx, dy in REFINE_CURRENT_TEMPLATE:
                    ctx <<= 1
                    xx, yy = x + dx, y + dy
                    if 0 <= xx < width and 0 <= yy < height:
                        ctx |= bits[yy * width + xx]
                for dx, dy in REFINE_MATCH_TEMPLATE:
                    ctx <<= 1
                    xx, yy = x + dx + ox, y + dy + oy
                    if 0 <= xx < ref_w and 0 <= yy < ref_h:
                        ctx |= ref_bits[yy * ref_w + xx]
                bits[y * width + x] = self.zp.decode_ctx(self.refine_ctx, ctx)
        return bits

    # -- placement --
    def place_relative(self, width, height):
        """Decode a relative location; return (left column, top row).

        Columns are 1-based, rows count from the bottom.  The first
        symbol is relative to a pseudo-symbol whose bottom-left corner
        is the image's top-left pixel, placed from column 0 (errata).
        """
        offset_type = self.zp.decode_ctx(self.offset_ctx, 0)
        if self.first is None or offset_type == 1:
            # FIRST: relative to first symbol of the current line
            # (or the pseudo-symbol for the very first placement).
            if self.first is None:
                ref_left, ref_bottom = 0, self.height
            else:
                ref_left, ref_bottom = self.first[0], self.first[1]
            dx = self.decode_int(CTX_NEW_LINE_COL, -262143, 262142)
            dy = self.decode_int(CTX_NEW_LINE_ROW, -262143, 262142)
            left, top = ref_left + dx, ref_bottom + dy
            bottom = top - height + 1
            self.first = (left, bottom, width, height)
            self.line_bottoms = [bottom]
        else:
            # PREVIOUS: relative to the previous symbol on the line.
            dx = self.decode_int(CTX_SAME_LINE_COL, -262143, 262142)
            dy = self.decode_int(CTX_SAME_LINE_ROW, -262143, 262142)
            left = self.prev[0] + self.prev[2] - 1 + dx
            if len(self.line_bottoms) >= 3:
                baseline = sorted(self.line_bottoms[-3:])[1]
            else:
                baseline = self.first[1]
            bottom = baseline + dy
            top = bottom + height - 1
            self.line_bottoms.append(bottom)
        if abs(left) > 1000000 or abs(top) > 1000000:
            raise JB2Error("JB2 symbol position out of bounds")
        self.prev = (left, top - height + 1, width, height)
        return left, top

    def add_blit(self, symbol_ref, width, height, bits, left, top):
        if len(self.blits) >= MAX_BLITS:
            raise JB2Error("JB2 blit count exceeds limit")
        # Blit coordinates name the trimmed shape's top-left pixel so
        # that painting symbols[symbol] at (x, y) reproduces the mask.
        # Library shapes are stored trimmed; copy records pass an
        # already-trimmed bitmap, for which the offset is zero.
        _, _, _, trim_dx, trim_dy = _trim(width, height, bits)
        x = left - 1 + trim_dx
        y = self.height - top + trim_dy
        self.blits.append((symbol_ref, x, y))
        x0, y0 = left - 1, self.height - top
        for row in range(height):
            yy = y0 + row
            if not 0 <= yy < self.height:
                continue
            base = row * width
            mask_base = yy * self.width
            for col in range(width):
                if bits[base + col]:
                    xx = x0 + col
                    if 0 <= xx < self.width:
                        self.mask[mask_base + xx] = 1

    def add_to_library(self, width, height, bits):
        if len(self.library) >= MAX_SYMBOLS:
            raise JB2Error("JB2 symbol count exceeds limit")
        tw, th, tbits, _, _ = _trim(width, height, bits)
        self.library.append((tw, th, tbits))

    def add_extra_shape(self, width, height, bits):
        if len(self.library) + len(self.extra_shapes) >= MAX_SYMBOLS:
            raise JB2Error("JB2 symbol count exceeds limit")
        tw, th, tbits, _, _ = _trim(width, height, bits)
        self.extra_shapes.append((tw, th, tbits))
        return ('extra', len(self.extra_shapes) - 1)

    # -- record stream --
    def run(self):
        started = False
        required_dict_seen = False
        for _ in range(MAX_RECORDS):
            if self.zp.overrun > MAX_OVERRUN_BITS:
                raise JB2Error("JB2 stream truncated")
            record = self.decode_int(CTX_RECORD, 0, 11)
            if record == 11:  # end of data
                if not started:
                    raise JB2Error("JB2 stream has no start record")
                return self
            if record == 9:
                if not started:
                    # Required shared dictionary.
                    if required_dict_seen:
                        raise JB2Error("JB2 duplicate dictionary record")
                    required_dict_seen = True
                    size = self.decode_int(CTX_DICT_SIZE, 0, 262142)
                    if self.is_dictionary:
                        raise JB2Error(
                            "JB2 dictionary requires a parent dictionary, "
                            "which decode_dictionary does not accept")
                    if self.dictionary is None:
                        raise JB2Error(
                            "JB2 image requires a shared dictionary "
                            f"({size} symbols) but none was provided")
                    if len(self.dictionary) != size:
                        raise JB2Error(
                            f"JB2 dictionary size mismatch: stream requires "
                            f"{size}, provided {len(self.dictionary)}")
                    self.library = list(self.dictionary)
                    self.total_symbol_pixels += sum(
                        w * h for w, h, _ in self.library)
                else:
                    # Numcoder reset: clear integer contexts only.
                    for ctx in self.num:
                        ctx.reset()
                continue
            if record == 10:  # comment
                length = self.decode_int(CTX_COMMENT_LEN, 0, 262142)
                for _ in range(length):
                    self.decode_int(CTX_COMMENT_OCTET, 0, 255)
                continue
            if record == 0:  # start of image / dictionary
                if started:
                    raise JB2Error("JB2 duplicate start record")
                width = self.decode_int(CTX_IMAGE_SIZE, 0, 262142)
                height = self.decode_int(CTX_IMAGE_SIZE, 0, 262142)
                refinement = self.zp.decode_ctx(self.refinement_flag_ctx, 0)
                if refinement:
                    raise JB2Error(
                        "JB2 eventual image refinement is not supported")
                if self.is_dictionary:
                    if width != 0 or height != 0:
                        raise JB2Error(
                            "JB2 dictionary start size must be 0x0")
                    self.width, self.height = 0, 0
                    self.mask = []
                else:
                    if width <= 0 or height <= 0 \
                            or width > MAX_IMAGE_DIM \
                            or height > MAX_IMAGE_DIM \
                            or width * height > MAX_IMAGE_PIXELS:
                        raise JB2Error(
                            f"JB2 image size {width}x{height} out of bounds")
                    self.width, self.height = width, height
                    self.mask = [0] * (width * height)
                started = True
                continue
            if not started:
                raise JB2Error("JB2 record before start record")
            if self.is_dictionary and record not in (2, 5):
                raise JB2Error(
                    f"JB2 record type {record} not allowed in dictionary")
            if record in (1, 2, 3, 8):
                width = self.decode_int(CTX_SYM_WIDTH, 0, 262142)
                height = self.decode_int(CTX_SYM_HEIGHT, 0, 262142)
                bits = self.decode_bitmap_direct(width, height)
                if record == 2:
                    self.add_to_library(width, height, bits)
                elif record == 8:
                    left = self.decode_int(CTX_COLUMN, 1, self.width)
                    top = self.decode_int(CTX_ROW, 1, self.height)
                    ref = self.add_extra_shape(width, height, bits)
                    self.add_blit(ref, width, height, bits, left, top)
                else:
                    left, top = self.place_relative(width, height)
                    if record == 1:
                        ref = ('library', len(self.library))
                        self.add_blit(ref, width, height, bits, left, top)
                        self.add_to_library(width, height, bits)
                    else:
                        ref = self.add_extra_shape(width, height, bits)
                        self.add_blit(ref, width, height, bits, left, top)
            elif record in (4, 5, 6, 7):
                if not self.library:
                    raise JB2Error(
                        "JB2 matched symbol with empty symbol library")
                index = self.decode_int(CTX_MATCH, 0, len(self.library) - 1)
                ref_symbol = self.library[index]
                if record == 7:
                    width, height, bits = ref_symbol
                    left, top = self.place_relative(width, height)
                    self.add_blit(('library', index),
                                  width, height, bits, left, top)
                else:
                    dw = self.decode_int(CTX_WIDTH_DIFF, -262143, 262142)
                    dh = self.decode_int(CTX_HEIGHT_DIFF, -262143, 262142)
                    width, height = ref_symbol[0] + dw, ref_symbol[1] + dh
                    bits = self.decode_bitmap_refine(width, height, ref_symbol)
                    if record == 5:
                        self.add_to_library(width, height, bits)
                    else:
                        left, top = self.place_relative(width, height)
                        if record == 4:
                            ref = ('library', len(self.library))
                            self.add_blit(ref, width, height, bits, left, top)
                            self.add_to_library(width, height, bits)
                        else:
                            ref = self.add_extra_shape(width, height, bits)
                            self.add_blit(ref, width, height, bits, left, top)
            else:  # unreachable: record range is 0..11
                raise JB2Error(f"JB2 unknown record type {record}")
        raise JB2Error("JB2 record count exceeds limit")


def decode_dictionary(djbz):
    """Decode a Djbz shared dictionary; return its list of symbols.

    Each symbol is (width, height, bits) with blank edges trimmed.
    A dictionary that itself requires a parent dictionary is rejected:
    the caller must resolve nested dictionaries first (the Swift
    interface has no parameter for it either).
    """
    stream = _JB2Stream(djbz, None, is_dictionary=True).run()
    return stream.library


def decode_mask(sjbz, dictionary=None):
    """Decode an Sjbz chunk.

    dictionary is the symbol list from decode_dictionary, or None.
    Returns ((width, height, bits), blits, symbols) where blits are
    (symbol, x, y) tuples in placement order (the order FGbz colors).
    Raises JB2Error if the stream requires a dictionary and none (or a
    wrong-sized one) was provided.
    """
    stream = _JB2Stream(sjbz, dictionary, is_dictionary=False).run()
    symbols = stream.library + stream.extra_shapes
    blits = []
    for (kind, index), x, y in stream.blits:
        symbol = index if kind == 'library' \
            else len(stream.library) + index
        blits.append((symbol, x, y))
    return (stream.width, stream.height, stream.mask), blits, symbols


def decode_foreground_colors(fgbz, blit_count):
    """Decode an FGbz chunk (spec 8.3.10).

    Returns a list of 0xRRGGBB colors, one per blit; a one-element list
    when every blit has the same color (single-color page; note the
    palette may still hold unused entries such as the background); or
    None when the chunk carries no correspondence data (version high
    bit clear -- the oracle renders such pages black, palette unused).
    The correspondence count must equal blit_count, as the oracle
    ignores/rejects palettes whose count differs.
    """
    if len(fgbz) < 3:
        raise JB2Error("FGbz chunk too short")
    version = fgbz[0]
    if version & 0x7F:
        raise JB2Error(f"FGbz version {version & 0x7F} not supported")
    palette_size = int.from_bytes(fgbz[1:3], 'big')
    if palette_size == 0 or palette_size >= 65535:
        raise JB2Error(f"FGbz palette size {palette_size} out of bounds")
    offset = 3 + 3 * palette_size
    if len(fgbz) < offset:
        raise JB2Error("FGbz palette truncated")
    palette = []
    for i in range(palette_size):
        b, g, r = fgbz[3 + 3 * i:6 + 3 * i]  # BGR order
        palette.append((r << 16) | (g << 8) | b)
    if not version & 0x80:
        return None
    if len(fgbz) < offset + 3:
        raise JB2Error("FGbz correspondence data truncated")
    data_size = int.from_bytes(fgbz[offset:offset + 3], 'big')
    if data_size != blit_count:
        raise JB2Error(
            f"FGbz correspondence count {data_size} != blit count "
            f"{blit_count}")
    try:
        indices = bzz_decode(fgbz[offset + 3:])
    except BZZError as exc:
        raise JB2Error(f"FGbz index BZZ stream corrupt: {exc}") from exc
    if len(indices) < 2 * data_size:
        raise JB2Error("FGbz index data truncated")
    colors = []
    for i in range(data_size):
        index = int.from_bytes(indices[2 * i:2 * i + 2], 'big')
        if index >= palette_size:
            raise JB2Error(f"FGbz palette index {index} out of range")
        colors.append(palette[index])
    if len(set(colors)) <= 1:
        return colors[:1]
    return colors


def _write_pbm(path, width, height, bits):
    with open(path, 'wb') as fh:
        fh.write(f"P4\n{width} {height}\n".encode())
        for y in range(height):
            byte = 0
            count = 0
            for x in range(width):
                byte = (byte << 1) | bits[y * width + x]
                count += 1
                if count == 8:
                    fh.write(bytes([byte]))
                    byte = count = 0
            if count:
                fh.write(bytes([byte << (8 - count)]))


if __name__ == '__main__':
    if len(sys.argv) not in (3, 4):
        print(__doc__)
        sys.exit(2)
    with open(sys.argv[1], 'rb') as fh:
        sjbz = fh.read()
    dictionary = None
    if len(sys.argv) == 4:
        with open(sys.argv[3], 'rb') as fh:
            dictionary = decode_dictionary(fh.read())
    try:
        (width, height, bits), blits, symbols = decode_mask(sjbz, dictionary)
    except JB2Error as exc:
        print(f"jb2_reference: {exc}", file=sys.stderr)
        sys.exit(1)
    _write_pbm(sys.argv[2], width, height, bits)
    print(f"{width}x{height}, {len(blits)} blits, {len(symbols)} symbols")
