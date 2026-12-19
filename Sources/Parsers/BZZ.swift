import Foundation

/// BZZ 解码器（DjVu TXTz 文本层压缩，D-24）。
///
/// 独立实现自 DjVu v3 规格（LizardTech, 2005-11）附录 3（Z′-coder 与
/// Table 9 状态表）与附录 4（BZZ 块结构），并应用公开记录的规格勘误：
/// - MPS 在 C ≥ Z 时判定（规格 Figure 1 写 C > Z）；
/// - MPS 仅当 A ≥ θ 且新区间需重整化（Z ≥ 0x8000）时迁移状态；
/// - pass-through 分割点为 0x8000 + A/2（规格 Figure 2 的 3A/8 属 IW44）；
/// - MTF 旋转对所有索引生效、freq[k]（规格误印 freq[j]）、频率溢出右移 24；
/// - Table 9 印刷/转录误格经 DjVuLibre 工具黑盒 oracle 逐格订正
///   （状态 97/151/163/191/195 的 Δ、状态 191/192 的 μ、状态 191 的 λ——λ 由第五波 IW44 oracle 订正，BZZ 样本未触发该迁移）。
/// 未复制 DjVuLibre 代码；DjVuLibre 仅作黑盒 oracle（bzz -e/-d、djvutxt、
/// cjb2/djvm/djvused 造真实 TXTz）验证。Python 原型见 Tools/bzz_reference.py，
/// 本文件为其等价移植（同一状态表、同一判定与旋转逻辑）。
///
/// 算法三层：ZP 自适应二进制算术解码 → 逆 MTF（频率排序秩还原）→ 逆 BWT。
/// 上下文跨块保留；块大小 0 为流终止；空输入（编码器对空数据输出零长流）
/// 解为空。损坏/截断流抛 ParseError.corrupt，不产出半截文本。
enum BZZDecoder {
    /// 单块上限（含 EOB 符号）：规格块至多约 4 MiB
    static let maxBlockSize = 4 * 1024 * 1024 + 1
    /// 总输出上限（TXTz 文本层场景，防恶意流膨胀）
    static let maxTotalSize = 64 * 1024 * 1024

    /// Table 9：(Δ, θ, μ=MPS 后下一状态, λ=LPS 后下一状态)，状态 0...250。
    /// MPS 为状态奇偶位（奇=1，偶=0）。
    private static let table: [(delta: Int, theta: Int, mu: Int, lambda: Int)] = [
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

    static func decode(_ data: [UInt8]) throws -> [UInt8] {
        if data.isEmpty { return [] }
        guard data.count >= 2 else {
            throw ParseError.corrupt("BZZ 流过短")
        }
        var zp = ZPDecoder(data: data)
        var contexts = [Int](repeating: 0, count: 262)
        var output: [UInt8] = []
        while true {
            let blockSize = zp.decodeRaw(bits: 24)
            if blockSize == 0 { break }
            guard blockSize <= maxBlockSize else {
                throw ParseError.corrupt("BZZ 块大小 \(blockSize) 超出上限")
            }
            output += try decodeBlock(zp: &zp, contexts: &contexts, blockSize: blockSize)
            guard output.count <= maxTotalSize else {
                throw ParseError.corrupt("BZZ 解压输出超出上限")
            }
            guard zp.overrunBits <= 64 else {
                throw ParseError.corrupt("BZZ 流截断")
            }
        }
        return output
    }

    private static func decodeBlock(zp: inout ZPDecoder, contexts: inout [Int],
                                    blockSize: Int) throws -> [UInt8] {
        var fshift = 0
        if zp.decodePassthru() == 1 {
            fshift = zp.decodePassthru() == 1 ? 2 : 1
        }
        var mtf = [UInt8](0...255)
        var freq = [0, 0, 0, 0]
        var fadd = 4
        var mtfno = 3
        var markerPos = -1
        var buffer = [UInt8](repeating: 0, count: blockSize)
        for i in 0..<blockSize {
            let ctxid = mtfno <= 1 ? mtfno : 2
            if zp.decode(contexts: &contexts, ctxid) == 1 {
                mtfno = 0
            } else if zp.decode(contexts: &contexts, ctxid + 3) == 1 {
                mtfno = 1
            } else if zp.decode(contexts: &contexts, 6) == 1 {
                mtfno = 2 + zp.decodeBin(contexts: &contexts, offset: 7, bits: 1)
            } else if zp.decode(contexts: &contexts, 8) == 1 {
                mtfno = 4 + zp.decodeBin(contexts: &contexts, offset: 9, bits: 2)
            } else if zp.decode(contexts: &contexts, 12) == 1 {
                mtfno = 8 + zp.decodeBin(contexts: &contexts, offset: 13, bits: 3)
            } else if zp.decode(contexts: &contexts, 20) == 1 {
                mtfno = 16 + zp.decodeBin(contexts: &contexts, offset: 21, bits: 4)
            } else if zp.decode(contexts: &contexts, 36) == 1 {
                mtfno = 32 + zp.decodeBin(contexts: &contexts, offset: 37, bits: 5)
            } else if zp.decode(contexts: &contexts, 68) == 1 {
                mtfno = 64 + zp.decodeBin(contexts: &contexts, offset: 69, bits: 6)
            } else if zp.decode(contexts: &contexts, 132) == 1 {
                mtfno = 128 + zp.decodeBin(contexts: &contexts, offset: 133, bits: 7)
            } else {
                mtfno = 256 // EOB
                buffer[i] = 0
                guard markerPos < 0 else {
                    throw ParseError.corrupt("BZZ 块内出现重复 EOB 标记")
                }
                markerPos = i
                continue
            }
            let symbol = mtf[mtfno]
            buffer[i] = symbol
            // 频率更新 + MTF 旋转（附录 4 伪代码）
            fadd = fadd + (fadd >> fshift)
            if fadd > 0x1000_0000 {
                fadd >>= 24
                freq = freq.map { $0 >> 24 }
            }
            let fc = mtfno < 4 ? fadd + freq[mtfno] : fadd
            var k = mtfno
            while k > 3 {
                mtf[k] = mtf[k - 1]
                k -= 1
            }
            while k > 0 && fc >= freq[k - 1] {
                mtf[k] = mtf[k - 1]
                freq[k] = freq[k - 1]
                k -= 1
            }
            mtf[k] = symbol
            freq[k] = fc
        }
        guard markerPos >= 0 else {
            throw ParseError.corrupt("BZZ 块无 EOB 标记（损坏或截断）")
        }
        // 逆 BWT（附录 4 伪代码）：EOB 占排序位置 0，不计入 count[0]
        let posc = buffer
        var count = [Int](repeating: 0, count: 256)
        var posn = [Int](repeating: 0, count: blockSize)
        for i in 0..<blockSize {
            let symbol = Int(posc[i])
            if i == markerPos {
                posn[i] = 0
            } else {
                posn[i] = count[symbol]
                count[symbol] += 1
            }
        }
        var last = 1
        for i in 0..<256 {
            let n = count[i]
            count[i] = last
            last += n
        }
        guard last == blockSize else {
            throw ParseError.corrupt("BZZ 逆 BWT 计数不一致")
        }
        var out = [UInt8](repeating: 0, count: blockSize)
        var k = 0
        last = blockSize - 1
        while last > 0 {
            last -= 1
            out[last] = posc[k]
            k = count[Int(posc[k])] + posn[k]
            guard k < blockSize else {
                throw ParseError.corrupt("BZZ 逆 BWT 线程越界")
            }
        }
        guard k == markerPos else {
            throw ParseError.corrupt("BZZ 逆 BWT 未终止于标记")
        }
        return Array(out[0..<(blockSize - 1)])
    }

    /// Z′-coder 解码器（附录 3 Figure 1/2 + 勘误）。
    private struct ZPDecoder {
        let data: [UInt8]
        var pos = 2 // 下一字节下标（首 2 字节已入 C）
        var bitPos = 0 // 当前字节内已取位数（MSB 先行）
        var a = 0
        var c: Int
        var overrunBits = 0 // 读过流尾的位数（规格：补 1）

        init(data: [UInt8]) {
            self.data = data
            // 调用方保证非空；单字节流按补 1 处理，最终由块校验报错
            let hi = Int(data[0])
            let lo = data.count > 1 ? Int(data[1]) : 0xFF
            c = (hi << 8) | lo
        }

        mutating func nextBit() -> Int {
            guard pos < data.count else {
                overrunBits += 1
                return 1
            }
            let bit = (Int(data[pos]) >> (7 - bitPos)) & 1
            bitPos += 1
            if bitPos == 8 {
                bitPos = 0
                pos += 1
            }
            return bit
        }

        mutating func renormalize() {
            while a >= 0x8000 {
                a = (a << 1) - 0x10000
                c = (c << 1) - 0x10000 + nextBit()
            }
        }

        mutating func decode(contexts: inout [Int], _ i: Int) -> Int {
            let k = contexts[i]
            let entry = BZZDecoder.table[k]
            var z = a + entry.delta
            let d = 0x6000 + ((z + a) >> 2)
            if z > d { z = d }
            let bit: Int
            if c >= z { // MPS（勘误：≥ 而非 >）
                bit = k & 1
                if a >= entry.theta && z >= 0x8000 { // 勘误：两条件同时
                    contexts[i] = entry.mu
                }
                a = z
            } else { // LPS
                bit = 1 - (k & 1)
                a = a + 0x10000 - z
                c = c + 0x10000 - z
                contexts[i] = entry.lambda
            }
            renormalize()
            return bit
        }

        mutating func decodePassthru() -> Int {
            let z = 0x8000 + (a >> 1) // 勘误：A/2 而非 3A/8
            let bit: Int
            if c >= z {
                bit = 0
                a = z
            } else {
                bit = 1
                a = a + 0x10000 - z
                c = c + 0x10000 - z
            }
            renormalize()
            return bit
        }

        mutating func decodeRaw(bits: Int) -> Int {
            var n = 1
            while n < (1 << bits) {
                n = (n << 1) + decodePassthru()
            }
            return n - (1 << bits)
        }

        mutating func decodeBin(contexts: inout [Int], offset: Int, bits: Int) -> Int {
            var n = 1
            while n < (1 << bits) {
                n = (n << 1) + decode(contexts: &contexts, offset + n - 1)
            }
            return n - (1 << bits)
        }
    }
}
