import Foundation

/// IW44 小波解码器（DjVu BG44/FG44 彩色/灰度层，第五波）。
///
/// 独立实现自 DjVu v3 规格（LizardTech, 2005-11）附录 1（IW44，§10）与
/// 附录 3（Z′-coder 与 Table 9 状态表），规格勘误靠 DjVuLibre 工具黑盒
/// oracle 逐像素差分订正（c44 造样本、ddjvu -format=ppm/pgm 对照，
/// 全部样本逐字节一致；Python 原型见 Tools/iw44_reference.py，本文件为
/// 其等价移植）。未复制 DjVuLibre 代码。订正点：
/// - IW44 的 pass-through 分割点为 0x8000 + 3A/8（BZZ 用 A/2，不可混用）；
///   MPS 在 C ≥ Z 时判定，且仅当 A ≥ θ 且新区间需重整化（Z ≥ 0x8000）
///   时迁移状态；
/// - Table 9 状态 191 的 λ 为 39 而非 38（38 会让随机噪声页在约第 96
///   slice 失步；其余误格订正与 BZZ.swift 同表）；
/// - 桶上下文数父系数中非零者（规格 §10.5.3.1 写零者），上限 3，
///   band 0 计数为 0；激活上下文按桶的 ACTIVE 标志分档（规格写块带）；
/// - 新激活系数取步长的 11/8（规格写 3/2）；精修取所选半区间中点
///   （保留 2s 以上位，bit=1 加 3s/2、bit=0 加 s/2）；
/// - 逆小波四抽头预测 c + ⌊(9(c₋₁+c₊₁) − (c₋₃+c₊₃) + 8)/16⌋，提升
///   c − ⌊(9(c₋₁+c₊₁) − (c₋₃+c₊₃) + 16)/32⌋，界外抽头填 0，但
///   4–7 样本的行尾奇抽头（下标 5、7）复制行内最后一个奇样本；
///   边缘两抽头预测 c + ⌊(c₋₁+c₊₁+1)/2⌋，行尾 c + c₋₁；
/// - 逆变换样本按 16 位回绕（不钳制；oracle 样本未触发溢出，此条按
///   公开记录的行为实现，未本地实测）；
/// - YCbCr→RGB：R = Y + Cr + ⌊Cr/2⌋，G = Y − ⌊Cb/4⌋ − ⌊3Cr/4⌋，
///   B = Y + 2Cb − ⌊Cb/4⌋（规格 §10.6.7 的 7Cb/4 有误），钳制 0–255；
///   灰度输出 127 − V（V 钳制 −128–127）；
/// - 色度延迟字节 bit7 = 0（仅彩色）为半分辨率色度：系数仍按全尺寸
///   网格编码，渲染时 Cb/Cr 取左下原点偶坐标样本（2×2 单元复制）；
/// - 块可为零数据字节（早期 slice 决策全为「否」）：Z′ 解码器读规格的
///   补 1 位，上下文/步长照常演进。上下文、band 计数、步长表与色度
///   延迟计数跨块保留，仅 Z′ 算术状态每块重置。
///
/// 渐进语义：只传入部分块/slice 时，解出该精度下的图像（更模糊），
/// 不报错；损坏/截断（非空块数据被读过头）抛 ParseError.corrupt。
/// Swift 未编译（本地无工具链），待 CI/真机销账。
struct IW44Image {
    let width: Int
    let height: Int
    let isColor: Bool
    /// 行优先、顶行起；彩色 RGB 三字节/像素，灰度一字节/像素
    let pixels: [UInt8]
}

enum IW44Decoder {
    static let maxDimension = 16384
    static let maxPixels = 32 * 1024 * 1024
    static let maxChunks = 64
    static let maxTotalSlices = 1000
    /// 非空块数据允许读过流尾的补 1 位数（截断判定）
    static let maxOverrunBits = 64

    /// Table 9：(Δ, θ, μ=MPS 后下一状态, λ=LPS 后下一状态)，状态 0...250。
    /// MPS 为状态低位。状态 191 的 λ 已按 oracle 订正为 39。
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

    /// band → (首桶, 末桶)；一桶 16 系数，一块 64 桶/1024 系数（表 2）
    private static let bandBuckets: [(Int, Int)] = [
        (0, 0), (1, 1), (2, 2), (3, 3), (4, 7),
        (8, 11), (12, 15), (16, 31), (32, 47), (48, 63),
    ]
    /// 步长表初值（表 4）；系数为 6 位小数定点
    private static let stepInit: [Int] = [
        0x4000, 0x8000, 0x8000, 0x10000, 0x10000, 0x10000,
        0x20000, 0x20000, 0x20000, 0x40000, 0x40000, 0x40000,
        0x80000, 0x40000, 0x40000, 0x80000,
    ]
    /// 每 band 的 slice 结束时减半的步长表下标（表 5）
    private static let bandSteps: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6], [7], [8], [9], [10],
        [11], [12], [13], [14], [15],
    ]

    /// 系数下标 → 步长表下标（表 3）
    private static func stepIndex(_ coef: Int) -> Int {
        switch coef {
        case ..<4: return coef
        case ..<8: return 4
        case ..<12: return 5
        case ..<16: return 6
        case ..<32: return 7
        case ..<48: return 8
        case ..<64: return 9
        case ..<128: return 10
        case ..<192: return 11
        case ..<256: return 12
        case ..<512: return 13
        case ..<768: return 14
        default: return 15
        }
    }

    /// 向下取整除法（Swift 的 / 向零截断，公式需要 floor）
    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// 同层 BG44 或 FG44 块按序传入，含首块尺寸头。
    static func decode(chunks: [[UInt8]]) throws -> IW44Image {
        guard !chunks.isEmpty else {
            throw ParseError.corrupt("IW44 无数据块")
        }
        guard chunks.count <= maxChunks else {
            throw ParseError.corrupt("IW44 数据块过多")
        }
        let first = chunks[0]
        guard first.count >= 9 else {
            throw ParseError.corrupt("IW44 首块短于 9 字节头")
        }
        guard first[0] == 0 else {
            throw ParseError.corrupt("IW44 首块 serial 不为 0")
        }
        guard (first[2] & 0x7F) == 1 else {
            throw ParseError.corrupt("IW44 主版本 \(first[2] & 0x7F) 不支持")
        }
        let isGray = (first[2] & 0x80) != 0
        let width = (Int(first[4]) << 8) | Int(first[5])
        let height = (Int(first[6]) << 8) | Int(first[7])
        guard width > 0, height > 0 else {
            throw ParseError.corrupt("IW44 图像尺寸为零")
        }
        guard width <= maxDimension, height <= maxDimension,
              width * height <= maxPixels else {
            throw ParseError.corrupt("IW44 图像 \(width)×\(height) 超出上限")
        }
        var delay = Int(first[8] & 0x7F)
        let halfChroma = !isGray && (first[8] & 0x80) == 0
        var comps = [Component(width: width, height: height)]
        if !isGray {
            comps.append(Component(width: width, height: height))
            comps.append(Component(width: width, height: height))
        }
        var totalSlices = 0
        for (index, chunk) in chunks.enumerated() {
            guard chunk.count >= 2 else {
                throw ParseError.corrupt("IW44 数据块短于 2 字节头")
            }
            guard Int(chunk[0]) == (index & 0xFF) else {
                throw ParseError.corrupt(
                    "IW44 块 serial \(chunk[0]) 与顺序 \(index) 不符")
            }
            let slices = Int(chunk[1])
            totalSlices += slices
            guard totalSlices <= maxTotalSlices else {
                throw ParseError.corrupt("IW44 slice 总数超出上限")
            }
            if slices == 0 { continue }
            let data = Array(chunk.dropFirst(index == 0 ? 9 : 2))
            var zp = ZPDecoder(data: data)
            for _ in 0..<slices {
                comps[0].decodeBand(zp: &zp)
                if !isGray && delay == 0 {
                    comps[1].decodeBand(zp: &zp)
                    comps[2].decodeBand(zp: &zp)
                }
                if delay > 0 { delay -= 1 }
            }
            guard data.isEmpty || zp.overrunBits <= maxOverrunBits else {
                throw ParseError.corrupt("IW44 块数据截断")
            }
        }
        let planes = comps.map { inverse($0) }
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * (isGray ? 1 : 3))
        for yy in 0..<height {
            let y = height - 1 - yy // 输出顶行起；平面行以左下为原点
            for x in 0..<width {
                if isGray {
                    pixels.append(UInt8(127 - reduce(planes[0][y * width + x])))
                } else {
                    let lum = reduce(planes[0][y * width + x]) + 128
                    let cx = halfChroma ? (x & ~1) : x
                    let cy = halfChroma ? (y & ~1) : y
                    let cb = reduce(planes[1][cy * width + cx])
                    let cr = reduce(planes[2][cy * width + cx])
                    let r = lum + cr + floorDiv(cr, 2)
                    let g = lum - floorDiv(cb, 4) - floorDiv(3 * cr, 4)
                    let b = lum + 2 * cb - floorDiv(cb, 4)
                    pixels.append(UInt8(max(0, min(255, r))))
                    pixels.append(UInt8(max(0, min(255, g))))
                    pixels.append(UInt8(max(0, min(255, b))))
                }
            }
        }
        return IW44Image(width: width, height: height,
                         isColor: !isGray, pixels: pixels)
    }

    /// 定点（6 位小数）→ 钳制 −128...127
    private static func reduce(_ v: Int32) -> Int {
        max(-128, min(127, floorDiv(Int(v) + 32, 64)))
    }

    /// 系数重排 + 逆小波变换；返回左下原点的行优先平面。
    /// 映射到图像外的系数照常编码但不参与重建（§10.6.3）。
    private static func inverse(_ comp: Component) -> [Int32] {
        let w = comp.width
        let h = comp.height
        var plane = [Int32](repeating: 0, count: w * h)
        for by in 0..<comp.blocksY {
            for bx in 0..<comp.blocksX {
                let base = (by * comp.blocksX + bx) * 1024
                for i in 0..<1024 {
                    let row = (((i >> 1) & 1) << 4) | (((i >> 3) & 1) << 3)
                        | (((i >> 5) & 1) << 2) | (((i >> 7) & 1) << 1)
                        | ((i >> 9) & 1)
                    let col = ((i & 1) << 4) | (((i >> 2) & 1) << 3)
                        | (((i >> 4) & 1) << 2) | (((i >> 6) & 1) << 1)
                        | ((i >> 8) & 1)
                    let x = bx * 32 + col
                    let y = by * 32 + row
                    if x < w && y < h {
                        plane[y * w + x] = comp.coeffs[base + i]
                    }
                }
            }
        }
        var s = 16
        while s >= 1 {
            // 先列后行（§10.6.4）；只动下标为 s 倍数的行/列
            var x = 0
            while x < w {
                transform(&plane, start: x, stride: s * w,
                          count: (h + s - 1) / s, isRow: false)
                x += s
            }
            var y = 0
            while y < h {
                transform(&plane, start: y * w, stride: s,
                          count: (w + s - 1) / s, isRow: true)
                y += s
            }
            s /= 2
        }
        return plane
    }

    /// 一条等距序列的提升 + 预测（16 位回绕）。
    private static func transform(_ plane: inout [Int32], start: Int,
                                  stride: Int, count: Int, isRow: Bool) {
        let kmax = count - 1
        guard kmax >= 1 else { return }
        var seq = [Int](repeating: 0, count: count)
        for k in 0..<count { seq[k] = Int(plane[start + k * stride]) }
        let orig = seq
        func tap(_ j: Int) -> Int {
            if j >= 0 && j <= kmax { return orig[j] }
            // 行尾外推勘误：仅 4–7 样本的行，奇抽头复制最后奇样本
            if isRow && j > kmax && j <= 7 && count >= 4 && count <= 7 {
                let lastOdd = (kmax % 2 == 1) ? kmax : kmax - 1
                if lastOdd >= 0 { return orig[lastOdd] }
            }
            return 0
        }
        var k = 0
        while k <= kmax { // 提升（更新）偶样本
            let v = orig[k] - floorDiv(
                9 * (tap(k - 1) + tap(k + 1)) - (tap(k - 3) + tap(k + 3)) + 16,
                32)
            seq[k] = Int(Int16(truncatingIfNeeded: v))
            k += 2
        }
        k = 1
        while k <= kmax { // 预测奇样本（用已更新的偶样本）
            let v: Int
            if k - 3 >= 0 && k + 3 <= kmax {
                v = seq[k] + floorDiv(
                    9 * (seq[k - 1] + seq[k + 1])
                        - (seq[k - 3] + seq[k + 3]) + 8, 16)
            } else if k + 1 <= kmax {
                v = seq[k] + floorDiv(seq[k - 1] + seq[k + 1] + 1, 2)
            } else {
                v = seq[k] + seq[k - 1]
            }
            seq[k] = Int(Int16(truncatingIfNeeded: v))
            k += 2
        }
        for i in 0..<count { plane[start + i * stride] = Int32(seq[i]) }
    }

    /// 单个颜色分量：系数块、步长表、98 个上下文、当前 band。
    /// 上下文布局：0 decode-buckets；1...80 decode-coefficients
    /// （band×8 + 块带 ACTIVE×4 + 父计数）；81...96 activate
    /// （桶 ACTIVE×8 + min(7, 剩余 potential)）；97 refine。
    private final class Component {
        let width: Int
        let height: Int
        let blocksX: Int
        let blocksY: Int
        /// 块序：底行起、行内左到右（§10.4.1）；每块 1024 系数
        var coeffs: [Int32]
        var steps: [Int]
        var ctx: [Int]
        var band = 0

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
            blocksX = (width + 31) / 32
            blocksY = (height + 31) / 32
            coeffs = [Int32](repeating: 0, count: blocksX * blocksY * 1024)
            steps = IW44Decoder.stepInit
            ctx = [Int](repeating: 0, count: 98)
        }

        func decodeBand(zp: inout ZPDecoder) {
            let band = self.band
            let (firstBucket, lastBucket) = IW44Decoder.bandBuckets[band]
            let bucketCount = lastBucket - firstBucket + 1
            for block in 0..<(blocksX * blocksY) {
                let base = block * 1024
                var coefActive = [Bool](repeating: false, count: 1024)
                var coefPotential = [Bool](repeating: false, count: 1024)
                var bucketActive: [Int: Bool] = [:]
                var bucketPotential: [Int: Bool] = [:]
                for b in firstBucket...lastBucket {
                    var ba = false
                    var bp = false
                    for j in 0..<16 {
                        let ci = b * 16 + j
                        let s = steps[IW44Decoder.stepIndex(ci)]
                        let act = s > 0 && s < 0x8000 && coeffs[base + ci] != 0
                        let pot = s > 0 && s < 0x8000 && coeffs[base + ci] == 0
                        coefActive[ci] = act
                        coefPotential[ci] = pot
                        ba = ba || act
                        bp = bp || pot
                    }
                    bucketActive[b] = ba
                    bucketPotential[b] = bp
                }
                let bandActive = bucketActive.values.contains(true)
                let bandPotential = bucketPotential.values.contains(true)

                // 第一遍：decode-buckets 决策（仅 16 桶 band 且无 active）
                var skip = false
                if bucketCount >= 16 && !bandActive && bandPotential {
                    skip = zp.decode(contexts: &ctx, 0) == 0
                }
                if !skip {
                    // 第二遍：逐桶 decode-coefficients 决策
                    var coefDecoding: [Int: Bool] = [:]
                    for b in firstBucket...lastBucket {
                        guard bucketPotential[b] == true else {
                            coefDecoding[b] = false
                            continue
                        }
                        var parent = 0
                        if band != 0 {
                            let t = b * 4
                            parent = min(3, (t..<(t + 4)).filter {
                                coeffs[base + $0] != 0
                            }.count)
                        }
                        let ctxi = 1 + band * 8 + (bandActive ? 4 : 0) + parent
                        coefDecoding[b] = zp.decode(contexts: &ctx, ctxi) == 1
                    }
                    // 第三遍：激活 potential 系数并解符号
                    for b in firstBucket...lastBucket {
                        guard coefDecoding[b] == true else { continue }
                        var potentialLeft = (0..<16).filter {
                            coefPotential[b * 16 + $0]
                        }.count
                        let ctxBase = 81 + (bucketActive[b] == true ? 8 : 0)
                        for j in 0..<16 {
                            let ci = b * 16 + j
                            guard coefPotential[ci] else { continue }
                            let ctxi = ctxBase + min(7, potentialLeft)
                            if zp.decode(contexts: &ctx, ctxi) == 1 {
                                let sign: Int32 =
                                    zp.decodePassthru() == 1 ? -1 : 1
                                let s = steps[IW44Decoder.stepIndex(ci)]
                                coeffs[base + ci] = sign * Int32((11 * s) / 8)
                                potentialLeft = 0
                            }
                            if potentialLeft > 0 { potentialLeft -= 1 }
                        }
                    }
                }
                // 第四遍：精修此前已 active 的系数
                for b in firstBucket...lastBucket {
                    for j in 0..<16 {
                        let ci = b * 16 + j
                        guard coefActive[ci] else { continue }
                        let s = steps[IW44Decoder.stepIndex(ci)]
                        let v = coeffs[base + ci]
                        let bit = abs(v) <= Int32(3 * s)
                            ? zp.decode(contexts: &ctx, 97)
                            : zp.decodePassthru()
                        let mag = (abs(Int(v)) & ~(2 * s - 1))
                            + (bit == 1 ? (3 * s) / 2 : s / 2)
                        coeffs[base + ci] = Int32(v > 0 ? mag : -mag)
                    }
                }
            }
            for si in IW44Decoder.bandSteps[band] {
                steps[si] /= 2
            }
            self.band = (band + 1) % 10
        }
    }

    /// Z′-coder 解码器（附录 3 + 勘误）；每块重置，上下文在分量内保留。
    private struct ZPDecoder {
        let data: [UInt8]
        var pos = 2 // 下一字节下标（首 2 字节已入 C）
        var bitPos = 0
        var a = 0
        var c: Int
        var overrunBits = 0 // 读过流尾的位数（规格补 1）

        init(data: [UInt8]) {
            self.data = data
            let hi = data.count > 0 ? Int(data[0]) : 0xFF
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
            let entry = IW44Decoder.table[k]
            var z = a + entry.delta
            let d = 0x6000 + ((z + a) >> 2)
            if z > d { z = d }
            let bit: Int
            if c >= z { // MPS（勘误：≥，且两条件同时才迁移）
                bit = k & 1
                if a >= entry.theta && z >= 0x8000 {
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
            let z = 0x8000 + ((3 * a) >> 3) // IW44 用 3A/8（BZZ 用 A/2）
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
    }
}
