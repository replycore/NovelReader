import XCTest
@testable import NovelReader

/// 第五波：DjVu JB2 掩膜解码器测试。
///
/// 向量来源（黑盒 oracle，非同源构造）：sjbzPage1/sjbzTiny 为 DjVuLibre
/// 3.5.28 `cjb2` 对文字形 PBM 的输出块字节原样摘录，期望掩膜与
/// `ddjvu -format=pbm` 逐像素一致（Python 原型 Tools/jb2_reference.py
/// 已对 cjb2/cpaldjvu 大页/噪声页/彩色页全集逐像素验证 0 差异）；
/// fgbzColor/fgbzRed 为 `cpaldjvu` 输出，期望颜色与 ddjvu PPM 前景
/// 逐像素一致。djbzCraft/sjbzCraft 为验证专用小编码器构造的流
/// （覆盖仅入字典/仅入图/非符号/注释/numcoder reset/共享字典记录，
/// oracle 编码器不产生这些记录），经手工拼 IFF + INCL 由 ddjvu
/// 渲染裁决逐像素一致后摘录。fgbzNoCorrespondence/fgbzBadIndex 为
/// 手工构造 FGbz，语义经 ddjvu 渲染确认（无对应数据渲染黑色；
/// 索引越界 oracle 报损坏）。Swift 移植未编译（本地无工具链），
/// 待 CI/真机销账。
final class Wave5JB2Tests: XCTestCase {

    private let sjbzPage1: [UInt8] = [
        0x80, 0x74, 0xB4, 0xC1, 0x2A, 0xA7, 0x55, 0xD1, 0xFB, 0x89, 0xE1, 0x5A,
        0xEE, 0x07, 0x51, 0xF9, 0x72, 0xF7, 0x47, 0xF9, 0x2A, 0x8C, 0x02, 0xE0,
        0xC2, 0x6D, 0x31, 0x9C, 0x6E, 0xB4, 0xE5, 0x22, 0xD5, 0x72, 0x4F, 0xEB,
        0xF8, 0x4B, 0xEB, 0x36, 0xB8, 0x55, 0x98, 0x16, 0xE4, 0x30, 0xC4, 0x24,
        0x75, 0x00, 0xC3, 0x74, 0x35, 0xE0, 0xDE, 0xA3, 0xEB, 0xDB, 0xE4, 0x96,
        0xBB, 0x1E, 0x42, 0x07, 0x50, 0xC2, 0x5B, 0x9E, 0x4E, 0x68, 0x76, 0x3C,
        0xBE, 0xE2, 0x1C, 0xBA, 0x50, 0x29, 0xCE, 0x92, 0x91, 0xA1, 0xB0, 0xF4,
        0x78, 0xD1, 0x49, 0x41, 0x27, 0x53, 0x99, 0x2F, 0x55, 0x0E, 0x3A, 0x16,
        0xC0, 0x40, 0xDF, 0x15, 0x97, 0x80, 0x09, 0x66, 0x42, 0xD3, 0x1F,
    ]

    private let sjbzTiny: [UInt8] = [
        0x87, 0x5D, 0x8B, 0xF5, 0x9B, 0xB7, 0x9F,
    ]

    private let djbzCraft: [UInt8] = [
        0xE7, 0x08, 0x7A, 0x54, 0x3C, 0xBE, 0xB2, 0x4F, 0x75, 0x6C, 0x3B, 0x04,
        0x7B, 0x75, 0x4F, 0x06, 0x30, 0xC5, 0x28, 0x9C, 0xF7, 0x9C, 0x4C, 0x65,
        0xB1, 0xB3, 0xF4, 0xB1, 0x34, 0x60, 0x3B, 0x9B, 0x09, 0x93, 0x93, 0x98,
        0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF,
    ]

    private let sjbzCraft: [UInt8] = [
        0x14, 0xE0, 0x08, 0xC1, 0x80, 0xD0, 0x23, 0x38, 0xA7, 0xC8, 0xB1, 0x30,
        0xD2, 0x39, 0x29, 0x0B, 0x65, 0x7B, 0x60, 0xC5, 0x91, 0x5B, 0x65, 0xEB,
        0x24, 0xF7, 0x47, 0xC0, 0x3B, 0x1B, 0xDF, 0x7B, 0x92, 0x59, 0x4F, 0x14,
        0x61, 0xA3, 0x61, 0x6D, 0xBB, 0x7B, 0xFA, 0x8A, 0x6B, 0xD2, 0x94, 0x0B,
        0xA8, 0xDC, 0x73, 0x54, 0xD6, 0xEF, 0x6E, 0x1C, 0xF7, 0x3E, 0x61, 0x05,
        0x1E, 0xEC, 0x1B, 0x7F, 0xE8, 0x9C, 0x6B, 0xBD, 0x07, 0xDE, 0x77, 0x63,
        0x58, 0x98, 0xB7, 0x91, 0x6B, 0xD4, 0x09, 0xF5, 0xB1, 0xBF, 0x0F, 0x8C,
        0xF1, 0x67, 0xBD, 0x6E, 0x87, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0xFF, 0xFF,
    ]

    private let fgbzColor: [UInt8] = [
        0x80, 0x00, 0x04, 0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xA0, 0x00,
        0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x16, 0xFF, 0xFF, 0xD2, 0xEE, 0xA1, 0x94,
        0x2F, 0xE3, 0x29, 0xC3, 0x2B, 0x81,
    ]

    private let fgbzRed: [UInt8] = [
        0x80, 0x00, 0x02, 0x1E, 0x1E, 0xC8, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x04,
        0xFF, 0xFF, 0xF6, 0x94, 0xEF,
    ]

    private let fgbzNoCorrespondence: [UInt8] = [
        0x00, 0x00, 0x03, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0xC8, 0x00,
    ]

    private let fgbzBadIndex: [UInt8] = [
        0x80, 0x00, 0x03, 0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0xC8, 0x00,
        0x00, 0x00, 0x23, 0xFF, 0xFF, 0xB8, 0xF4, 0x1D, 0x16, 0xC1, 0x17, 0xDF,
    ]

    private func fnv1a(_ bits: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for bit in bits {
            hash ^= UInt64(bit)
            hash &*= 1099511628211
        }
        return hash
    }

    func testJB2TinyMask() throws {
        let (mask, blits, symbols) = try JB2Decoder.decodeMask(
            sjbz: sjbzTiny, dictionary: nil)
        XCTAssertEqual(mask.width, 17)
        XCTAssertEqual(mask.height, 13)
        XCTAssertEqual(blits.count, 1)
        XCTAssertEqual(blits[0].symbol, 0)
        XCTAssertEqual(blits[0].x, 7)
        XCTAssertEqual(blits[0].y, 5)
        XCTAssertEqual(symbols.count, 1)
        XCTAssertEqual(symbols[0].width, 2)
        XCTAssertEqual(symbols[0].height, 2)
        // 前景像素恰为 (7,5) (8,5) (7,6)
        var foreground: [String] = []
        for y in 0..<mask.height {
            for x in 0..<mask.width where mask.bits[y * mask.width + x] != 0 {
                foreground.append("\(x),\(y)")
            }
        }
        XCTAssertEqual(foreground, ["7,5", "8,5", "7,6"])
    }

    func testJB2PageMaskAndBlits() throws {
        let (mask, blits, symbols) = try JB2Decoder.decodeMask(
            sjbz: sjbzPage1, dictionary: nil)
        XCTAssertEqual(mask.width, 300)
        XCTAssertEqual(mask.height, 145)
        XCTAssertEqual(blits.count, 35)
        XCTAssertEqual(symbols.count, 7)
        XCTAssertEqual(mask.bits.reduce(0) { $0 + Int($1) }, 4770)
        XCTAssertEqual(fnv1a(mask.bits), 0x227C_C798_F53A_9857)
        XCTAssertEqual(blits.prefix(4).map { [$0.symbol, $0.x, $0.y] },
                       [[0, 20, 20], [1, 39, 20], [2, 58, 20], [0, 77, 20]])
        // 按 blits 顺序绘制 symbols[symbol] 复现掩膜（FGbz 上色前提）
        var canvas = [UInt8](repeating: 0, count: mask.width * mask.height)
        for blit in blits {
            let symbol = symbols[blit.symbol]
            for y in 0..<symbol.height {
                for x in 0..<symbol.width
                where symbol.bits[y * symbol.width + x] != 0 {
                    canvas[(blit.y + y) * mask.width + blit.x + x] = 1
                }
            }
        }
        XCTAssertEqual(canvas, mask.bits)
    }

    func testJB2SharedDictionary() throws {
        let dictionary = try JB2Decoder.decodeDictionary(djbzCraft)
        XCTAssertEqual(dictionary.symbols.count, 3)
        let (mask, blits, symbols) = try JB2Decoder.decodeMask(
            sjbz: sjbzCraft, dictionary: dictionary)
        XCTAssertEqual(mask.width, 140)
        XCTAssertEqual(mask.height, 90)
        XCTAssertEqual(symbols.count, 10)
        XCTAssertEqual(mask.bits.reduce(0) { $0 + Int($1) }, 613)
        XCTAssertEqual(fnv1a(mask.bits), 0xED04_DDD8_FD95_876C)
        XCTAssertEqual(blits.map { [$0.symbol, $0.x, $0.y] },
                       [[0, 10, 10], [1, 25, 10], [7, 40, 10], [8, 11, 31],
                        [3, 30, 30], [4, 45, 30], [9, 10, 60], [2, 65, 30],
                        [6, 80, 30]])
    }

    func testJB2DictionaryRequiredButMissing() {
        // 流要求共享字典而未提供：明确报错，不得静默解错
        XCTAssertThrowsError(try JB2Decoder.decodeMask(
            sjbz: sjbzCraft, dictionary: nil))
    }

    func testFGbzPerBlitColors() throws {
        let colors = try JB2Decoder.decodeForegroundColors(
            fgbzColor, blitCount: 22)
        XCTAssertEqual(colors, [
            0xFF0000, 0xFF0000, 0xFF0000, 0x0000FF, 0x0000FF, 0x0000FF,
            0x0000FF, 0x0000FF, 0x00A000, 0x00A000, 0x00A000, 0xFF0000,
            0xFF0000, 0xFF0000, 0x0000FF, 0x0000FF, 0x0000FF, 0x0000FF,
            0x0000FF, 0x0000FF, 0x00A000, 0x00A000,
        ])
    }

    func testFGbzSingleColorAndNoCorrespondence() throws {
        // 单色页返回单元素（调色板含未用背景色条目亦然）
        XCTAssertEqual(try JB2Decoder.decodeForegroundColors(
            fgbzRed, blitCount: 4), [0xC81E1E])
        // 无对应数据返回 nil
        XCTAssertNil(try JB2Decoder.decodeForegroundColors(
            fgbzNoCorrespondence, blitCount: 35))
    }

    func testJB2CorruptStreamsThrow() {
        XCTAssertThrowsError(try JB2Decoder.decodeMask(
            sjbz: [], dictionary: nil))
        XCTAssertThrowsError(try JB2Decoder.decodeMask(
            sjbz: [1, 2, 3, 4, 5, 6, 7, 8], dictionary: nil))
        // 真实 Sjbz 截断一半：不得产出半截掩膜
        XCTAssertThrowsError(try JB2Decoder.decodeMask(
            sjbz: Array(sjbzPage1.prefix(sjbzPage1.count / 2)),
            dictionary: nil))
        XCTAssertThrowsError(try JB2Decoder.decodeDictionary(
            Array(djbzCraft.prefix(10))))
    }

    func testFGbzCorruptThrows() {
        // 索引越界
        XCTAssertThrowsError(try JB2Decoder.decodeForegroundColors(
            fgbzBadIndex, blitCount: 35))
        // 对应数据个数与 blit 数不符
        XCTAssertThrowsError(try JB2Decoder.decodeForegroundColors(
            fgbzColor, blitCount: 21))
        // 截断
        XCTAssertThrowsError(try JB2Decoder.decodeForegroundColors(
            Array(fgbzColor.prefix(5)), blitCount: 22))
    }
}
