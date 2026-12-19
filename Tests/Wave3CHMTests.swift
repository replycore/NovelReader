import XCTest
@testable import NovelReader

/// 第三波子任务 C：CHM LZX 解码器测试（实验性，未经真实 CHM 样本验证）。
///
/// ⚠️ 同源风险：下列字节流向量是按与解码器相同的规格理解手工反推构造的
/// （位打包脚本按 MS-PATCH/libmspack 规则生成），只能证明实现自洽，
/// 不能证明与真实 CHM 编码器兼容。真实样本验证前不得据此宣称「支持 CHM」。
/// 构造推导（窗口 32KB → 位置槽 30 → 主树 256+30×8=496 元素，长度树 249）：
/// - 字面向量：verbatim 块（类型 001 + 24 位长 4）；主树仅 'A'(65)/'B'(66)
///   码长 1（规范码 A=0、B=1）；pretree 码长 {16:1, 18:1}（码 16→0、18→1），
///   65 个零与 189 个零用符号 18 的游程（20+5 位），A/B 长度增量符号
///   (0-16) mod 17 = 1；主树后半 240 与长度树 249 全零，pretree {17:1,18:1}；
///   尾随字面码 0,1,0,1。位流 MSB 先行打包进小端 16 位字。
/// - 匹配向量：主树 'A'/'B'/256/288 码长均为 2（规范码 00/01/10/11）；
///   288 = 256+(4<<3|0)：槽 4（基准 4、extra 1 位值 0 → 偏移 4-2+0=2）、长度头 0
///   → 长 2，产出 "AB" 后复制 "AB"，R0 更新为 2；
///   256 = 256+(0<<3|0)：槽 0 即 R0=2、长 2，再复制 "AB" → "ABABAB"。
///   pretree 前半 {15:1,18:1}（码长 2 的增量符号 (0-15) mod 17 = 2），
///   后半 {15:1,17:2,18:2}（码 15→0、17→10、18→11），31/207 个零用 18 游程。
/// - E8 向量：uncompressed 块（类型 011 + 24 位长 16），对齐 16 位后
///   R0/R1/R2 各 u32=1，原始数据 "ABCD" + 0xE8 + abs=100(u32 LE) + "xxxxxxx"；
///   帧长 16>10 且未压缩块置 intelStarted，E8 在帧内偏移 4，
///   rel = abs - curpos = 100 - 4 = 96（libmspack 公式）。
final class Wave3CHMTests: XCTestCase {

    // MARK: 规格常量（出处见 LZX.swift 文件头）

    func testPositionSlotConstants() {
        // libmspack position_slots：窗口位 15…21 → 槽数
        XCTAssertEqual(LZXDecoder.positionSlotCount(windowBits: 15), 30)
        XCTAssertEqual(LZXDecoder.positionSlotCount(windowBits: 17), 34)
        XCTAssertEqual(LZXDecoder.positionSlotCount(windowBits: 21), 50)
        XCTAssertNil(LZXDecoder.positionSlotCount(windowBits: 14))
        XCTAssertNil(LZXDecoder.positionSlotCount(windowBits: 22))
        // 主树元素数 = 256 + 槽×8（MS-PATCH §2.4）；32KB 窗口 → 496
        XCTAssertEqual(256 + 30 * 8, 496)
        XCTAssertEqual(LZXDecoder.lengthTreeCount, 249)
        XCTAssertEqual(LZXDecoder.frameSize, 32768)
        // extra bits：槽<4 为 0，4≤槽<36 为 槽/2-1，≥36 为 17
        XCTAssertEqual(LZXDecoder.extraBits(slot: 0), 0)
        XCTAssertEqual(LZXDecoder.extraBits(slot: 3), 0)
        XCTAssertEqual(LZXDecoder.extraBits(slot: 4), 1)
        XCTAssertEqual(LZXDecoder.extraBits(slot: 30), 14)
        XCTAssertEqual(LZXDecoder.extraBits(slot: 35), 16)
        XCTAssertEqual(LZXDecoder.extraBits(slot: 36), 17)
        XCTAssertEqual(LZXDecoder.extraBits(slot: 49), 17)
        // 位置基准（MS-PATCH 位置槽表 / libmspack position_base）
        XCTAssertEqual(LZXDecoder.positionBase(slot: 0), 0)
        XCTAssertEqual(LZXDecoder.positionBase(slot: 3), 3)
        XCTAssertEqual(LZXDecoder.positionBase(slot: 4), 4)
        XCTAssertEqual(LZXDecoder.positionBase(slot: 5), 6)
        XCTAssertEqual(LZXDecoder.positionBase(slot: 30), 32768)
    }

    // MARK: 手工向量

    func testLiteralOnlyFrame() throws {
        let compressed: [UInt8] = [
            0x00, 0x20, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00,
            0x1C, 0x02, 0x7F, 0xC0, 0xF8, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x88, 0x00, 0xFF, 0x7F, 0xE0, 0xFF, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x21, 0x02, 0xFF, 0xFF, 0xCA, 0xFF, 0x00, 0x80,
        ]
        let out = try LZXDecoder.decompress(
            compressed: compressed, windowBits: 15, resetIntervalFrames: 2,
            uncompressedLength: 4, frameOffsets: [0])
        XCTAssertEqual(out, Array("ABAB".utf8))
    }

    func testMatchWithSlot4ThenR0() throws {
        let compressed: [UInt8] = [
            0x00, 0x20, 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x00,
            0x1C, 0x02, 0x7F, 0xC0, 0xF8, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x10, 0x81, 0xBF, 0x35, 0xFF, 0xFF, 0x00, 0xBB, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x87, 0x08, 0xFF, 0xFF, 0x23, 0xFF,
            0x00, 0xA0,
        ]
        let out = try LZXDecoder.decompress(
            compressed: compressed, windowBits: 15, resetIntervalFrames: 2,
            uncompressedLength: 6, frameOffsets: [0])
        XCTAssertEqual(out, Array("ABABAB".utf8))
    }

    func testE8TranslationUncompressedBlock() throws {
        let compressed: [UInt8] = [
            0x00, 0x60, 0x00, 0x02,                       // 类型 3 + 长 16 + 对齐
            0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
            0x41, 0x42, 0x43, 0x44, 0xE8, 0x64, 0x00, 0x00, 0x00,
            0x78, 0x78, 0x78, 0x78, 0x78, 0x78, 0x78,
        ]
        let out = try LZXDecoder.decompress(
            compressed: compressed, windowBits: 15, resetIntervalFrames: 2,
            uncompressedLength: 16, frameOffsets: [0])
        var expected = Array("ABCD".utf8)
        expected += [0xE8, 96, 0, 0, 0]                  // rel = 100 - 4
        expected += Array("xxxxxxx".utf8)
        XCTAssertEqual(out, expected)
    }

    // MARK: 失败路径（明确报错，不出乱码）

    func testBadBlockTypeThrows() {
        // 类型 0（无效）+ 长 4
        let compressed: [UInt8] = [0x00, 0x00, 0x80, 0x00]
        XCTAssertThrowsError(try LZXDecoder.decompress(
            compressed: compressed, windowBits: 15, resetIntervalFrames: 2,
            uncompressedLength: 4, frameOffsets: [0]))
    }

    func testTruncatedStreamThrows() {
        let compressed: [UInt8] = [0x00, 0x20]
        XCTAssertThrowsError(try LZXDecoder.decompress(
            compressed: compressed, windowBits: 15, resetIntervalFrames: 2,
            uncompressedLength: 4, frameOffsets: [0]))
    }

    func testFrameOffsetCountMismatchThrows() {
        XCTAssertThrowsError(try LZXDecoder.decompress(
            compressed: [0, 0], windowBits: 15, resetIntervalFrames: 2,
            uncompressedLength: 70000, frameOffsets: [0]))
    }

    func testUnsupportedWindowBitsThrows() {
        XCTAssertThrowsError(try LZXDecoder.decompress(
            compressed: [0, 0], windowBits: 25, resetIntervalFrames: 2,
            uncompressedLength: 4, frameOffsets: [0]))
    }
}
