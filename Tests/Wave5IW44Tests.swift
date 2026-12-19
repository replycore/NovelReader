import XCTest
@testable import NovelReader

/// 第五波：DjVu BG44/FG44 的 IW44 小波解码器测试。
///
/// 向量来源（黑盒 oracle，非同源构造）：DjVuLibre 3.5.28 `c44 -slice 74`
/// 编码 32×32 灰度/彩色样本（渐变 + 锐边 + 纯色），BG44 块字节原样
/// 摘录；期望像素与 `ddjvu -format=pgm/ppm` 输出逐字节一致（FNV-1a
/// 64 位哈希 + 抽样像素）。Python 原型（Tools/iw44_reference.py）已对
/// 同向量及更大样本集逐字节验证通过；Swift 移植未编译（本地无工具链），
/// 待 CI/真机销账。
final class Wave5IW44Tests: XCTestCase {

    private let gray32Chunk: [UInt8] = [
        0x00, 0x4A, 0x81, 0x02, 0x00, 0x20, 0x00, 0x20, 0x00, 0xB2, 0x1C, 0x66,
        0xA0, 0x27, 0xF3, 0xE8, 0x0B, 0x6F, 0xA8, 0xCB, 0x0C, 0xD9, 0x69, 0xE9,
        0xE5, 0x34, 0x00, 0x67, 0xE3, 0xEC, 0x41, 0x32, 0x49, 0x9F, 0x16, 0x21,
        0x9E, 0x02, 0x0A, 0xA4, 0x08, 0xB6, 0xF2, 0xFD, 0x3D, 0x8F, 0x15, 0x4D,
        0x9B, 0xF8, 0x53, 0xE7, 0x4B,
    ]

    private let color32Chunk: [UInt8] = [
        0x00, 0x4A, 0x01, 0x02, 0x00, 0x20, 0x00, 0x20, 0x8A, 0xF3, 0xEC, 0x39,
        0x7D, 0xE8, 0xFB, 0xFE, 0xFA, 0xFB, 0x7B, 0x16, 0xF5, 0x74, 0x4B, 0xBA,
        0xA3, 0xFF, 0xBF, 0xE2, 0xF9, 0xE1, 0x8D, 0x0D, 0x5B, 0xEF, 0xB6, 0xEC,
        0xA9, 0xD5, 0xE8, 0x3C, 0xE5, 0x8D, 0x38, 0x48, 0xCC, 0x43, 0x46, 0xD1,
        0xB6, 0x91, 0xAB, 0x2C, 0x2D, 0x78, 0xB6, 0x41, 0xEA, 0x3A, 0x70, 0xCC,
        0x31, 0xFF, 0xA1, 0x1E, 0x2F,
    ]

    /// 渐进两块：首块 20 slice 零数据字节，次块 54 slice
    private let color32ProgChunk1: [UInt8] = [
        0x00, 0x14, 0x01, 0x02, 0x00, 0x20, 0x00, 0x20, 0x8A,
    ]

    private let color32ProgChunk2: [UInt8] = [
        0x01, 0x36, 0x86, 0x1D, 0x98, 0x6B, 0x4E, 0xE3, 0xDF, 0x5F, 0x6F, 0x62,
        0xDE, 0xAE, 0x89, 0x77, 0x54, 0x7F, 0xF7, 0xFC, 0x9F, 0x56, 0x93, 0x43,
        0x56, 0xFB, 0xED, 0xBB, 0x2A, 0x75, 0x77, 0x51, 0x68, 0x78, 0x03, 0x71,
        0x0C, 0x12, 0x30, 0x0C, 0x03, 0x4D, 0x0C, 0xCB, 0xC9, 0x0D, 0x2D, 0x90,
        0x7B, 0x39, 0xD8, 0x35, 0xB9, 0x8E, 0x1B, 0x37, 0xAD,
    ]

    private func fnv1a(_ pixels: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in pixels {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return hash
    }

    func testIW44Gray32() throws {
        let image = try IW44Decoder.decode(chunks: [gray32Chunk])
        XCTAssertEqual(image.width, 32)
        XCTAssertEqual(image.height, 32)
        XCTAssertFalse(image.isColor)
        XCTAssertEqual(image.pixels.count, 32 * 32)
        XCTAssertEqual(fnv1a(image.pixels), 0x94FC_610A_1B47_7BAB)
        XCTAssertEqual(Array(image.pixels.prefix(8)),
                       [21, 25, 30, 35, 40, 45, 49, 54])
    }

    func testIW44Color32() throws {
        let image = try IW44Decoder.decode(chunks: [color32Chunk])
        XCTAssertEqual(image.width, 32)
        XCTAssertEqual(image.height, 32)
        XCTAssertTrue(image.isColor)
        XCTAssertEqual(image.pixels.count, 32 * 32 * 3)
        XCTAssertEqual(fnv1a(image.pixels), 0x19C0_80A8_F76E_2909)
        XCTAssertEqual(Array(image.pixels.prefix(9)),
                       [0, 26, 0, 5, 26, 0, 12, 24, 0])
    }

    func testIW44ProgressiveChunksMatchSingleChunk() throws {
        // 只给首块（20 slice、零数据）应解出当前精度而不报错
        let partial = try IW44Decoder.decode(chunks: [color32ProgChunk1])
        XCTAssertEqual(partial.width, 32)
        XCTAssertEqual(partial.pixels.count, 32 * 32 * 3)
        // 两块齐全与单块 74 slice 逐字节一致
        let full = try IW44Decoder.decode(
            chunks: [color32ProgChunk1, color32ProgChunk2])
        XCTAssertEqual(fnv1a(full.pixels), 0x19C0_80A8_F76E_2909)
    }

    func testIW44CorruptStreamsThrow() {
        // 无块
        XCTAssertThrowsError(try IW44Decoder.decode(chunks: []))
        // 首块 serial 不为 0
        var badSerial = gray32Chunk
        badSerial[0] = 1
        XCTAssertThrowsError(try IW44Decoder.decode(chunks: [badSerial]))
        // 首块短于 9 字节头
        XCTAssertThrowsError(
            try IW44Decoder.decode(chunks: [Array(gray32Chunk.prefix(5))]))
        // 尺寸为零
        var zeroSize = gray32Chunk
        zeroSize[4] = 0
        zeroSize[5] = 0
        XCTAssertThrowsError(try IW44Decoder.decode(chunks: [zeroSize]))
        // 数据截断（只剩头 + 2 字节数据，74 slice 读过头）
        let truncated = Array(gray32Chunk.prefix(11))
        XCTAssertThrowsError(try IW44Decoder.decode(chunks: [truncated]))
        // 后续块 serial 跳号
        var badSecond = color32ProgChunk2
        badSecond[0] = 7
        XCTAssertThrowsError(try IW44Decoder.decode(
            chunks: [color32ProgChunk1, badSecond]))
    }
}
