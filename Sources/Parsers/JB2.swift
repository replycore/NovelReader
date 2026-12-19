import Foundation

/// JB2 掩膜解码器（DjVu Sjbz/Djbz/FGbz，第五波）。
///
/// 独立实现自 DjVu v3 规格（LizardTech, 2005-11）附录 2（JB2 编码）、
/// §8.3.10（FGbz）与附录 3（Z′-coder），并应用公开记录的规格勘误：
/// - 整数编码 phase 2：解出 0 表示值在所测范围内（规格 §11.2.5.2 写 1）；
/// - 首行从列 0 放置（规格 §11.5.8 暗示列 1）；列号其余为 1 基
///   （像素 x = 列号 − 1），行号自底计数（像素 y = 高 − 顶行号）；
/// - 允许范围预定的整数决策不编码，但整数树仍穿过这些决策下降
///   （上下文节点身份由完整决策路径决定）。
/// ZP 状态表与 BZZ.swift 同源（Table 9 含黑盒订正格），此处复制一份
/// （BZZ 的表为 private）；改表时两处须同步。未复制 DjVuLibre 代码；
/// DjVuLibre 仅作黑盒 oracle：cjb2/cpaldjvu 造真实样本、ddjvu 渲染逐像素
/// 对比（单页/大页/噪声页/彩色页全 0 差异），oracle 编码器不产生的记录
/// 类型（仅入字典/仅入图/非符号/注释/numcoder reset/共享字典+INCL）
/// 用验证专用小编码器构造流、经 ddjvu 渲染裁决。Python 原型见
/// Tools/jb2_reference.py，本文件为其等价移植。Swift 未编译（本地无
/// 工具链），待 CI/真机销账。
///
/// 坐标约定：
/// - JB2Mask.bits 行优先、行 0 = 顶行，1 = 前景；
/// - JB2Blit(symbol, x, y)：symbols[symbol] 的左上像素落在掩膜 (x, y)，
///   与 bits 同一顶行坐标系；x/y 可落在掩膜外（绘制时须裁剪）；
/// - symbols 前段为符号库（共享字典符号在前，空白边已裁剪），其后是
///   仅入图/非符号形状（按放置序追加、同样裁剪），故 blit.symbol 恒为
///   symbols 的合法下标；按 blits 顺序绘制 symbols[symbol] 即复现掩膜，
///   也是 FGbz 逐 blit 上色的顺序。
struct JB2Mask {
    let width: Int
    let height: Int
    let bits: [UInt8]
}

struct JB2Blit {
    let symbol: Int
    let x: Int
    let y: Int
}

/// 共享形状字典（Djbz 解码结果），由 decodeMask 消费。
struct JB2Dictionary {
    let symbols: [(width: Int, height: Int, bits: [UInt8])]
}

enum JB2Decoder {
    static let maxImageDimension = 65535
    static let maxImagePixels = 64 * 1024 * 1024
    static let maxSymbolDimension = 65535
    static let maxSymbolPixels = 16 * 1024 * 1024
    static let maxTotalSymbolPixels = 64 * 1024 * 1024
    static let maxSymbols = 100_000
    static let maxBlits = 200_000
    static let maxRecords = 400_000
    static let maxOverrunBits = 128

    /// 解码 Djbz 共享字典。字典自身再引用父字典（嵌套 INCL）时抛
    /// unsupportedFeature：本接口无父字典参数，调用方须先解析嵌套。
    static func decodeDictionary(_ djbz: [UInt8]) throws -> JB2Dictionary {
        let stream = try JB2StreamDecoder(data: djbz, dictionary: nil,
                                           isDictionary: true).run()
        return JB2Dictionary(symbols: stream.library.map {
            (width: $0.width, height: $0.height, bits: $0.bits)
        })
    }

    /// 解码 Sjbz 掩膜。流内含共享字典要求记录而 dictionary 为 nil
    /// （或符号数不符）时抛 ParseError.corrupt 明确报错；dictionary
    /// 传入但流未要求时忽略该字典（符号库从空开始）。
    static func decodeMask(sjbz: [UInt8], dictionary: JB2Dictionary?) throws
        -> (mask: JB2Mask, blits: [JB2Blit],
            symbols: [(width: Int, height: Int, bits: [UInt8])]) {
        let stream = try JB2StreamDecoder(data: sjbz, dictionary: dictionary,
                                           isDictionary: false).run()
        let symbols = (stream.library + stream.extraShapes).map {
            (width: $0.width, height: $0.height, bits: $0.bits)
        }
        let blits = stream.blits.map { entry -> JB2Blit in
            let symbol: Int
            switch entry.ref {
            case .library(let index): symbol = index
            case .extra(let index): symbol = stream.library.count + index
            }
            return JB2Blit(symbol: symbol, x: entry.x, y: entry.y)
        }
        return (mask: JB2Mask(width: stream.width, height: stream.height,
                              bits: stream.mask),
                blits: blits, symbols: symbols)
    }

    /// 解码 FGbz 前景色（规格 §8.3.10，索引经 BZZ 压缩）。
    /// 返回逐 blit 的 0xRRGGBB 颜色（与 decodeMask 的 blits 同序）；
    /// 全部 blit 同色（单色页，调色板可含未用条目如背景色）时返回
    /// 单元素；版本高位清零、无对应数据时返回 nil（oracle 对此渲染
    /// 为黑色、调色板不用）。对应数据个数须等于 blitCount（oracle
    /// 对不符的调色板忽略/拒绝），不符或索引越界抛 corrupt。
    static func decodeForegroundColors(_ fgbz: [UInt8], blitCount: Int) throws
        -> [UInt32]? {
        guard fgbz.count >= 3 else {
            throw ParseError.corrupt("FGbz 块过短")
        }
        let version = fgbz[0]
        guard version & 0x7F == 0 else {
            throw ParseError.unsupportedFeature(
                "FGbz 版本 \(version & 0x7F) 暂不支持")
        }
        let paletteSize = (Int(fgbz[1]) << 8) | Int(fgbz[2])
        guard paletteSize > 0 && paletteSize < 65535 else {
            throw ParseError.corrupt("FGbz 调色板大小 \(paletteSize) 越界")
        }
        let paletteEnd = 3 + 3 * paletteSize
        guard fgbz.count >= paletteEnd else {
            throw ParseError.corrupt("FGbz 调色板截断")
        }
        var palette: [UInt32] = []
        palette.reserveCapacity(paletteSize)
        for i in 0..<paletteSize {
            let b = UInt32(fgbz[3 + 3 * i])     // BGR 序
            let g = UInt32(fgbz[3 + 3 * i + 1])
            let r = UInt32(fgbz[3 + 3 * i + 2])
            palette.append((r << 16) | (g << 8) | b)
        }
        guard version & 0x80 != 0 else { return nil }
        guard fgbz.count >= paletteEnd + 3 else {
            throw ParseError.corrupt("FGbz 对应数据截断")
        }
        let dataSize = (Int(fgbz[paletteEnd]) << 16)
            | (Int(fgbz[paletteEnd + 1]) << 8) | Int(fgbz[paletteEnd + 2])
        guard dataSize == blitCount else {
            throw ParseError.corrupt(
                "FGbz 对应数据个数 \(dataSize) 与 blit 数 \(blitCount) 不符")
        }
        let indices: [UInt8]
        do {
            indices = try BZZDecoder.decode(Array(fgbz[(paletteEnd + 3)...]))
        } catch {
            throw ParseError.corrupt("FGbz 索引 BZZ 流损坏")
        }
        guard indices.count >= 2 * dataSize else {
            throw ParseError.corrupt("FGbz 索引数据截断")
        }
        var colors: [UInt32] = []
        colors.reserveCapacity(dataSize)
        for i in 0..<dataSize {
            let index = (Int(indices[2 * i]) << 8) | Int(indices[2 * i + 1])
            guard index < paletteSize else {
                throw ParseError.corrupt("FGbz 调色板索引 \(index) 越界")
            }
            colors.append(palette[index])
        }
        if Set(colors).count <= 1 {
            return Array(colors.prefix(1))
        }
        return colors
    }
}

// MARK: - 内部实现

private struct JB2Symbol {
    let width: Int
    let height: Int
    let bits: [UInt8]
}

private enum JB2SymbolRef {
    case library(Int)
    case extra(Int)
}

/// 整数上下文（规格 Table 7；正文写 15 个，表格与 §11.4.10.1
/// 「第十六个」计为 16 个）。
private enum JB2IntContext {
    static let record = 0
    static let imageSize = 1
    static let match = 2
    static let symbolWidth = 3
    static let symbolHeight = 4
    static let widthDiff = 5
    static let heightDiff = 6
    static let column = 7
    static let row = 8
    static let sameLineColumn = 9
    static let sameLineRow = 10
    static let newLineColumn = 11
    static let newLineRow = 12
    static let commentLength = 13
    static let commentOctet = 14
    static let dictionarySize = 15
}

/// Z′-coder 解码器（附录 3 + 勘误，与 BZZ.swift 同一判定）。
/// JB2 不用 pass-through 位（那是 BZZ/IW44 的变体），全部决策带上下文。
private struct JB2ZPDecoder {
    let data: [UInt8]
    var pos = 2
    var bitPos = 0
    var a = 0
    var c: Int
    var overrunBits = 0

    init(data: [UInt8]) throws {
        guard data.count >= 2 else {
            throw ParseError.corrupt("JB2 流过短")
        }
        self.data = data
        c = (Int(data[0]) << 8) | Int(data[1])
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

    mutating func decodeState(_ state: Int) -> (bit: Int, newState: Int) {
        let entry = JB2StreamDecoder.table[state]
        var z = a + entry.delta
        let d = 0x6000 + ((z + a) >> 2)
        if z > d { z = d }
        let bit: Int
        let newState: Int
        if c >= z { // MPS（勘误：≥ 而非 >）
            bit = state & 1
            newState = (a >= entry.theta && z >= 0x8000) ? entry.mu : state
            a = z
        } else { // LPS
            bit = 1 - (state & 1)
            a = a + 0x10000 - z
            c = c + 0x10000 - z
            newState = entry.lambda
        }
        while a >= 0x8000 {
            a = (a << 1) - 0x10000
            c = (c << 1) - 0x10000 + nextBit()
        }
        return (bit, newState)
    }

    mutating func decode(contexts: inout [Int], _ i: Int) -> Int {
        let result = decodeState(contexts[i])
        contexts[i] = result.newState
        return result.bit
    }
}

/// 一个整数上下文：二叉决策树，每节点一个 Z′ 状态。
/// 节点键：kind 0=phase1 符号，1=phase2 范围测试（k=范围序号），
/// 2=phase3 位（k=范围序号，path/pathLen=已走位路径）。
private struct JB2NumNodeKey: Hashable {
    let kind: Int
    let negative: Bool
    let k: Int
    let path: Int
    let pathLength: Int
}

private final class JB2NumContext {
    var nodes: [JB2NumNodeKey: Int] = [:]

    func bit(zp: inout JB2ZPDecoder, key: JB2NumNodeKey) -> Int {
        let result = zp.decodeState(nodes[key] ?? 0)
        nodes[key] = result.newState
        return result.bit
    }

    func reset() { nodes.removeAll() }
}

private final class JB2StreamDecoder {
    /// Table 9：(Δ, θ, μ, λ)，状态 0...250，与 BZZ.swift 同表。
    static let table: [(delta: Int, theta: Int, mu: Int, lambda: Int)] = [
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

    private static let directTemplate: [(Int, Int)] = [
        (-1, -2), (0, -2), (1, -2),
        (-2, -1), (-1, -1), (0, -1), (1, -1), (2, -1),
        (-2, 0), (-1, 0),
    ]
    private static let refineCurrentTemplate: [(Int, Int)] = [
        (-1, -1), (0, -1), (1, -1), (-1, 0),
    ]
    private static let refineMatchTemplate: [(Int, Int)] = [
        (0, -1), (-1, 0), (0, 0), (1, 0), (-1, 1), (0, 1), (1, 1),
    ]

    private var zp: JB2ZPDecoder
    private let dictionary: JB2Dictionary?
    private let isDictionary: Bool
    private var numContexts = (0..<16).map { _ in JB2NumContext() }
    private var directContexts = [Int](repeating: 0, count: 1024)
    private var refineContexts = [Int](repeating: 0, count: 2048)
    private var offsetContext = [0]
    private var refinementFlagContext = [0]

    private(set) var library: [JB2Symbol] = []
    private(set) var extraShapes: [JB2Symbol] = []
    private(set) var blits: [(ref: JB2SymbolRef, x: Int, y: Int)] = []
    private(set) var width = 0
    private(set) var height = 0
    private(set) var mask: [UInt8] = []

    /// 当前文本行首符号 / 前一符号：(左列号, 底行号, 宽, 高)
    private var first: (left: Int, bottom: Int, width: Int, height: Int)?
    private var prev: (left: Int, bottom: Int, width: Int, height: Int)?
    private var lineBottoms: [Int] = []
    private var totalSymbolPixels = 0

    init(data: [UInt8], dictionary: JB2Dictionary?, isDictionary: Bool) throws {
        zp = try JB2ZPDecoder(data: data)
        self.dictionary = dictionary
        self.isDictionary = isDictionary
    }

    // MARK: 整数编码（规格 §11.2.5 + 勘误）

    private func decodeInt(_ ctxId: Int, _ low: Int, _ high: Int) throws -> Int {
        if low == high { return low }
        let ctx = numContexts[ctxId]
        // Phase 1：符号（0=负，1=非负）
        let negative: Bool
        if high < 0 {
            negative = true
        } else if low >= 0 {
            negative = false
        } else {
            negative = ctx.bit(zp: &zp, key: JB2NumNodeKey(
                kind: 0, negative: false, k: 0, path: 0, pathLength: 0)) == 0
        }
        var vlo: Int
        var vhi: Int
        if negative {
            vlo = -min(high, -1) - 1
            vhi = -low - 1
        } else {
            vlo = max(low, 0)
            vhi = high
        }
        // Phase 2：范围 0, 1-2, 3-6, 7-14, …；勘误：0 表示在范围内
        var k = 0
        var rangeLow = 0
        while true {
            let rlo = k == 0 ? 0 : (1 << k) - 1
            let rhi = k == 0 ? 0 : (1 << (k + 1)) - 2
            if rhi < vlo {
                k += 1
                continue
            }
            let inRange: Bool
            if vlo >= rlo && vhi <= rhi {
                inRange = true
            } else {
                inRange = ctx.bit(zp: &zp, key: JB2NumNodeKey(
                    kind: 1, negative: negative, k: k,
                    path: 0, pathLength: 0)) == 0
            }
            if inRange {
                vlo = max(vlo, rlo)
                vhi = min(vhi, rhi)
                rangeLow = rlo
                break
            }
            vlo = max(vlo, rhi + 1)
            k += 1
            guard k <= 24 else {
                throw ParseError.corrupt("JB2 整数越界")
            }
        }
        // Phase 3：范围内精确偏移，MSB 先行
        var v = 0
        if k > 0 {
            var lo = vlo - rangeLow
            var hi = vhi - rangeLow
            var offset = 0
            var path = 0
            var pathLength = 0
            var i = k - 1
            while i >= 0 {
                let block = 1 << i
                let mid = ((lo >> (i + 1)) << (i + 1)) + block
                let can0 = lo < mid
                let can1 = hi >= mid
                let bit: Int
                if can0 && can1 {
                    bit = ctx.bit(zp: &zp, key: JB2NumNodeKey(
                        kind: 2, negative: negative, k: k,
                        path: path, pathLength: pathLength))
                } else {
                    bit = can1 ? 1 : 0
                }
                path = (path << 1) | bit
                pathLength += 1
                if bit == 1 {
                    offset |= block
                    lo = max(lo, mid)
                } else {
                    hi = min(hi, mid - 1)
                }
                i -= 1
            }
            v = rangeLow + offset
        }
        return negative ? -v - 1 : v
    }

    // MARK: 位图

    private func checkSymbolSize(_ width: Int, _ height: Int) throws {
        guard width >= 0, height >= 0,
              width <= JB2Decoder.maxSymbolDimension,
              height <= JB2Decoder.maxSymbolDimension,
              width * height <= JB2Decoder.maxSymbolPixels else {
            throw ParseError.corrupt("JB2 符号尺寸 \(width)x\(height) 越界")
        }
        totalSymbolPixels += width * height
        guard totalSymbolPixels <= JB2Decoder.maxTotalSymbolPixels else {
            throw ParseError.corrupt("JB2 符号总像素超出上限")
        }
    }

    private func decodeBitmapDirect(width: Int, height: Int) throws -> [UInt8] {
        try checkSymbolSize(width, height)
        var bits = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var ctx = 0
                for (dx, dy) in Self.directTemplate {
                    ctx <<= 1
                    let xx = x + dx
                    let yy = y + dy
                    if xx >= 0 && xx < width && yy >= 0 && yy < height {
                        ctx |= Int(bits[yy * width + xx])
                    }
                }
                bits[y * width + x] = UInt8(
                    zp.decode(contexts: &directContexts, ctx))
            }
        }
        return bits
    }

    private func decodeBitmapRefine(width: Int, height: Int,
                                    ref: JB2Symbol) throws -> [UInt8] {
        try checkSymbolSize(width, height)
        // 几何中心对齐：偶数列取左中列、偶数行取下中行（规格 §11.5.10）
        let ox = ((ref.width - 1) >> 1) - ((width - 1) >> 1)
        let oy = ref.height / 2 - height / 2
        var bits = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var ctx = 0
                for (dx, dy) in Self.refineCurrentTemplate {
                    ctx <<= 1
                    let xx = x + dx
                    let yy = y + dy
                    if xx >= 0 && xx < width && yy >= 0 && yy < height {
                        ctx |= Int(bits[yy * width + xx])
                    }
                }
                for (dx, dy) in Self.refineMatchTemplate {
                    ctx <<= 1
                    let xx = x + dx + ox
                    let yy = y + dy + oy
                    if xx >= 0 && xx < ref.width && yy >= 0 && yy < ref.height {
                        ctx |= Int(ref.bits[yy * ref.width + xx])
                    }
                }
                bits[y * width + x] = UInt8(
                    zp.decode(contexts: &refineContexts, ctx))
            }
        }
        return bits
    }

    private func trim(width: Int, height: Int, bits: [UInt8])
        -> (symbol: JB2Symbol, dx: Int, dy: Int) {
        var x0 = width
        var x1 = -1
        var y0 = height
        var y1 = -1
        for y in 0..<height {
            for x in 0..<width where bits[y * width + x] != 0 {
                if x < x0 { x0 = x }
                if x > x1 { x1 = x }
                if y < y0 { y0 = y }
                if y > y1 { y1 = y }
            }
        }
        guard x1 >= 0 else {
            return (JB2Symbol(width: 0, height: 0, bits: []), 0, 0)
        }
        var out: [UInt8] = []
        out.reserveCapacity((x1 - x0 + 1) * (y1 - y0 + 1))
        for y in y0...y1 {
            for x in x0...x1 {
                out.append(bits[y * width + x])
            }
        }
        return (JB2Symbol(width: x1 - x0 + 1, height: y1 - y0 + 1, bits: out),
                x0, y0)
    }

    // MARK: 放置

    /// 解相对位置，返回 (左列号, 顶行号)。列号 1 基、行号自底计数；
    /// 首符号相对伪符号（底左角 = 图像左上像素）且从列 0 放置（勘误）。
    private func placeRelative(width: Int, height: Int) throws
        -> (left: Int, top: Int) {
        let offsetType = zp.decode(contexts: &offsetContext, 0)
        let left: Int
        let top: Int
        if first == nil || offsetType == 1 {
            // FIRST：相对当前行首符号（首个放置时为伪符号）
            let refLeft = first?.left ?? 0
            let refBottom = first?.bottom ?? self.height
            let dx = try decodeInt(JB2IntContext.newLineColumn, -262143, 262142)
            let dy = try decodeInt(JB2IntContext.newLineRow, -262143, 262142)
            left = refLeft + dx
            top = refBottom + dy
            first = (left, top - height + 1, width, height)
            lineBottoms = [top - height + 1]
        } else {
            // PREVIOUS：相对同行前一符号，基线为近三符号底边中位数
            // （不足三个时为行首符号底边）
            guard let prevSymbol = prev, let firstSymbol = first else {
                throw ParseError.corrupt("JB2 同行放置无前置符号")
            }
            let dx = try decodeInt(JB2IntContext.sameLineColumn, -262143, 262142)
            let dy = try decodeInt(JB2IntContext.sameLineRow, -262143, 262142)
            left = prevSymbol.left + prevSymbol.width - 1 + dx
            let baseline: Int
            if lineBottoms.count >= 3 {
                baseline = lineBottoms.suffix(3).sorted()[1]
            } else {
                baseline = firstSymbol.bottom
            }
            let bottom = baseline + dy
            top = bottom + height - 1
            lineBottoms.append(bottom)
        }
        guard abs(left) <= 1_000_000 && abs(top) <= 1_000_000 else {
            throw ParseError.corrupt("JB2 符号位置越界")
        }
        prev = (left, top - height + 1, width, height)
        return (left, top)
    }

    private func recordBlit(ref: JB2SymbolRef, width: Int, height: Int,
                            bits: [UInt8], left: Int, top: Int,
                            trimDX: Int, trimDY: Int) throws {
        guard blits.count < JB2Decoder.maxBlits else {
            throw ParseError.corrupt("JB2 blit 数超出上限")
        }
        // blit 坐标指裁剪后形状的左上像素，绘制 symbols[symbol]
        // 于 (x, y) 即复现掩膜（复制记录的位图已裁剪，偏移为 0）。
        blits.append((ref, left - 1 + trimDX, self.height - top + trimDY))
        let x0 = left - 1
        let y0 = self.height - top
        for row in 0..<height {
            let yy = y0 + row
            guard yy >= 0 && yy < self.height else { continue }
            for col in 0..<width where bits[row * width + col] != 0 {
                let xx = x0 + col
                if xx >= 0 && xx < self.width {
                    mask[yy * self.width + xx] = 1
                }
            }
        }
    }

    private func addToLibrary(_ symbol: JB2Symbol) throws {
        guard library.count < JB2Decoder.maxSymbols else {
            throw ParseError.corrupt("JB2 符号数超出上限")
        }
        library.append(symbol)
    }

    private func addExtraShape(_ symbol: JB2Symbol) throws -> JB2SymbolRef {
        guard library.count + extraShapes.count < JB2Decoder.maxSymbols else {
            throw ParseError.corrupt("JB2 符号数超出上限")
        }
        extraShapes.append(symbol)
        return .extra(extraShapes.count - 1)
    }

    // MARK: 记录流

    func run() throws -> JB2StreamDecoder {
        var started = false
        var requiredDictionarySeen = false
        for _ in 0..<JB2Decoder.maxRecords {
            guard zp.overrunBits <= JB2Decoder.maxOverrunBits else {
                throw ParseError.corrupt("JB2 流截断")
            }
            let record = try decodeInt(JB2IntContext.record, 0, 11)
            switch record {
            case 11: // end of data
                guard started else {
                    throw ParseError.corrupt("JB2 流无起始记录")
                }
                return self
            case 9:
                if !started {
                    // 共享字典要求
                    guard !requiredDictionarySeen else {
                        throw ParseError.corrupt("JB2 字典要求记录重复")
                    }
                    requiredDictionarySeen = true
                    let size = try decodeInt(
                        JB2IntContext.dictionarySize, 0, 262142)
                    if isDictionary {
                        throw ParseError.unsupportedFeature(
                            "JB2 字典嵌套引用父字典，暂不支持（须先解析嵌套字典）")
                    }
                    guard let dictionary else {
                        throw ParseError.corrupt(
                            "JB2 图像需要共享字典（\(size) 个符号）但未提供")
                    }
                    guard dictionary.symbols.count == size else {
                        throw ParseError.corrupt(
                            "JB2 字典符号数不符：流要求 \(size)，提供 \(dictionary.symbols.count)")
                    }
                    library = dictionary.symbols.map {
                        JB2Symbol(width: $0.width, height: $0.height, bits: $0.bits)
                    }
                    totalSymbolPixels += library.reduce(0) {
                        $0 + $1.width * $1.height
                    }
                } else {
                    // numcoder reset：只清整数上下文
                    for ctx in numContexts { ctx.reset() }
                }
            case 10: // comment
                let length = try decodeInt(
                    JB2IntContext.commentLength, 0, 262142)
                for _ in 0..<length {
                    _ = try decodeInt(JB2IntContext.commentOctet, 0, 255)
                }
            case 0: // start of image / dictionary
                guard !started else {
                    throw ParseError.corrupt("JB2 起始记录重复")
                }
                let w = try decodeInt(JB2IntContext.imageSize, 0, 262142)
                let h = try decodeInt(JB2IntContext.imageSize, 0, 262142)
                let refinement = zp.decode(
                    contexts: &refinementFlagContext, 0)
                guard refinement == 0 else {
                    throw ParseError.unsupportedFeature(
                        "JB2 图像精修数据（eventual refinement）暂不支持")
                }
                if isDictionary {
                    guard w == 0 && h == 0 else {
                        throw ParseError.corrupt("JB2 字典起始尺寸须为 0x0")
                    }
                    width = 0
                    height = 0
                    mask = []
                } else {
                    guard w > 0, h > 0,
                          w <= JB2Decoder.maxImageDimension,
                          h <= JB2Decoder.maxImageDimension,
                          w * h <= JB2Decoder.maxImagePixels else {
                        throw ParseError.corrupt("JB2 图像尺寸 \(w)x\(h) 越界")
                    }
                    width = w
                    height = h
                    mask = [UInt8](repeating: 0, count: w * h)
                }
                started = true
            default:
                guard started else {
                    throw ParseError.corrupt("JB2 记录出现在起始记录之前")
                }
                if isDictionary && record != 2 && record != 5 {
                    throw ParseError.corrupt(
                        "JB2 记录类型 \(record) 不允许出现在字典中")
                }
                try handleSymbolRecord(record)
            }
        }
        throw ParseError.corrupt("JB2 记录数超出上限")
    }

    private func handleSymbolRecord(_ record: Int) throws {
        switch record {
        case 1, 2, 3, 8:
            let w = try decodeInt(JB2IntContext.symbolWidth, 0, 262142)
            let h = try decodeInt(JB2IntContext.symbolHeight, 0, 262142)
            let bits = try decodeBitmapDirect(width: w, height: h)
            let trimmed = trim(width: w, height: h, bits: bits)
            switch record {
            case 2:
                try addToLibrary(trimmed.symbol)
            case 8:
                let left = try decodeInt(JB2IntContext.column, 1, width)
                let top = try decodeInt(JB2IntContext.row, 1, height)
                let ref = try addExtraShape(trimmed.symbol)
                try recordBlit(ref: ref, width: w, height: h, bits: bits,
                               left: left, top: top,
                               trimDX: trimmed.dx, trimDY: trimmed.dy)
            case 1:
                let (left, top) = try placeRelative(width: w, height: h)
                try recordBlit(ref: .library(library.count),
                               width: w, height: h, bits: bits,
                               left: left, top: top,
                               trimDX: trimmed.dx, trimDY: trimmed.dy)
                try addToLibrary(trimmed.symbol)
            default: // 3
                let (left, top) = try placeRelative(width: w, height: h)
                let ref = try addExtraShape(trimmed.symbol)
                try recordBlit(ref: ref, width: w, height: h, bits: bits,
                               left: left, top: top,
                               trimDX: trimmed.dx, trimDY: trimmed.dy)
            }
        case 4, 5, 6, 7:
            guard !library.isEmpty else {
                throw ParseError.corrupt("JB2 匹配符号但符号库为空")
            }
            let index = try decodeInt(
                JB2IntContext.match, 0, library.count - 1)
            let refSymbol = library[index]
            if record == 7 {
                let (left, top) = try placeRelative(
                    width: refSymbol.width, height: refSymbol.height)
                try recordBlit(ref: .library(index),
                               width: refSymbol.width,
                               height: refSymbol.height,
                               bits: refSymbol.bits,
                               left: left, top: top, trimDX: 0, trimDY: 0)
            } else {
                let dw = try decodeInt(JB2IntContext.widthDiff, -262143, 262142)
                let dh = try decodeInt(JB2IntContext.heightDiff, -262143, 262142)
                let w = refSymbol.width + dw
                let h = refSymbol.height + dh
                let bits = try decodeBitmapRefine(
                    width: w, height: h, ref: refSymbol)
                let trimmed = trim(width: w, height: h, bits: bits)
                switch record {
                case 5:
                    // 注：DjVuLibre 解码器对图像流中的 type 5 报错
                    // （其实测行为），规格允许且字典流中正常；此处按
                    // 规格支持，真实文件 Sjbz 中不应出现。
                    try addToLibrary(trimmed.symbol)
                case 4:
                    let (left, top) = try placeRelative(width: w, height: h)
                    try recordBlit(ref: .library(library.count),
                                   width: w, height: h, bits: bits,
                                   left: left, top: top,
                                   trimDX: trimmed.dx, trimDY: trimmed.dy)
                    try addToLibrary(trimmed.symbol)
                default: // 6
                    let (left, top) = try placeRelative(width: w, height: h)
                    let ref = try addExtraShape(trimmed.symbol)
                    try recordBlit(ref: ref, width: w, height: h, bits: bits,
                                   left: left, top: top,
                                   trimDX: trimmed.dx, trimDY: trimmed.dy)
                }
            }
        default:
            throw ParseError.corrupt("JB2 未知记录类型 \(record)")
        }
    }
}
