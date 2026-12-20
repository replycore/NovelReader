import XCTest
@testable import NovelReader

/// D-47 UnRAR 真解压：样本由官方 rar 工具构造（RAR5 压缩漫画 / RAR4 压缩包内书 /
/// RAR5 加密头），本地已用 vendored 包装层编译验证逐字节一致。
final class Wave12UnRARTests: XCTestCase {
    private func tempFile(_ name: String, _ base64: String) throws -> URL {
        let data = try XCTUnwrap(Data(base64Encoded: base64))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    // RAR5 -m5 压缩：pages/001.jpg、pages/002.jpg，各 2406 字节可压缩伪 JPEG
    private let comic5Base64 =
        "UmFyIRoHAQDz4YLrCwEFBwAGAQGAgIAA7rBbAysCAwugAATmErCDAh77M/6ABQENcGFnZXMvMDAyLmpwZwoDEwPCJ2utPbAuwoUdREQvsikQkkYgwaVwF/E+j/s1G2w4W1lzDp91+eDjxdLDKwIDC6AABOYSsIMCoehKoIAFAQ1wYWdlcy8wMDEuanBnCgMTA8Ina1wSry7ChR1ERC+yKRCCSCDBpXAX8T6P+zUbbDhbWXMOn3X54LsFG1odAgMLAAEA+IMBgAABBXBhZ2VzCgMTA8Ina1wSry4dd1ZRAwUEAA=="
    // RAR4（rar 6.24 -ma4 -m5）压缩：book.txt 7417 字节
    private let book4Base64 =
        "UmFyIRoHAM+QcwAADQAAAAAAAADN8nQgkC0AYQAAAPkcAAADUtwghtVelF0dNQgAsIEAAGJvb2sudHh0APALiHcJEADL5M73CnVItajgCCoLQ1KKCCKQRcYYSRqcFT5WtDh8t47Juo7AewbrmX3q1Qy6uHqjduekDIsW8TqTgypHe036rst+FKvKxdMnrp5RG/2AA4/2AA7X+wAHa/2AA7vExD17AEAHAA=="
    // RAR5 加密头（-hp）：无口令必须明确报错
    private let encrypted5Base64 =
        "UmFyIRoHAQB8VeaQIQQAAAEPU0N/J5VyCZACiCy93lcGv6DuYhZBhnJQlzmJs/TC1CuncYjysT3kLEqKy4nuh8AAJuSttymaOZxsPtjBT81HH5bUJmhg8juoHnRWXiiXJuCxb1V+ZtHzcomT6otoL9mcGzyZXWw/L90BCS9vAqfbX6vfTDD2EDRNf7Dk7545kw57XDIlX4EdeK5NRt27h1Px8s2lWrTVq7DDWD1JL31uamq9N835oMvnKcBXqudbGiY25gSuMSfDWF6nuQR89pPOGUyw8So0ed4jEZlkpu6n9ZSyTsUygeJQVeDaKyqmSKNTA1CIuOyiiUon/YgazoaZ9pkxjWZ+bzJ+DSL4y6HgctYYkPEdaX8lpldZ/OQdcfZ0yYZbQmqrnzlfVbtopcNLF1HMXw4DlLm3nDe/"

    func testRAR5CompressedComicPages() throws {
        let url = try tempFile("comic5.cbr", comic5Base64)
        let entries = try RARParser.extractEntries(url: url)
        XCTAssertEqual(entries.map(\.name), ["pages/001.jpg", "pages/002.jpg"])
        for (index, entry) in entries.enumerated() {
            var expected = Data([0xFF, 0xD8, 0xFF, 0xE0])
            let unit = Data("page\(index + 1)-".utf8)
            for _ in 0..<400 { expected.append(unit) }
            expected.append(Data([0xFF, 0xD9]))
            XCTAssertEqual(entry.data, expected)
        }
        let workDir = url.deletingLastPathComponent()
        let book = try RARParser.parse(url: url, workDir: workDir)
        XCTAssertEqual(book.chapters.first?.imageNames, ["0000.jpg", "0001.jpg"])
        XCTAssertNil(try RARParser.bookEntries(url: url))
    }

    func testRAR4CompressedBookEntry() throws {
        let url = try tempFile("book4.rar", book4Base64)
        let inner = try XCTUnwrap(RARParser.bookEntries(url: url))
        XCTAssertEqual(inner.map(\.name), ["book.txt"])
        let text = try XCTUnwrap(String(data: inner[0].data, encoding: .utf8))
        XCTAssertTrue(text.hasPrefix("第一章 雾起\n"))
        XCTAssertEqual(inner[0].data.count, 7417)
        // 无图片页时漫画解析明确报错（包内书走导入入口）
        XCTAssertThrowsError(try RARParser.parse(
            url: url, workDir: url.deletingLastPathComponent())) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("没有图片页") == true)
        }
    }

    func testRAREncryptedExplicitError() throws {
        let url = try tempFile("enc5.rar", encrypted5Base64)
        XCTAssertThrowsError(try RARParser.extractEntries(url: url)) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("已加密") == true)
        }
    }

    func testRARInvalidDataExplicitError() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("bad.cbr")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a rar archive at all".utf8).write(to: url)
        XCTAssertThrowsError(try RARParser.extractEntries(url: url)) {
            XCTAssertTrue(($0 as? ParseError)?.errorDescription?.contains("损坏") == true)
        }
    }

    func testFormatGradingRARFullSupport() {
        XCTAssertTrue(BookFormat.wave4.contains("cbr"))
        XCTAssertTrue(BookFormat.wave4.contains("rar"))
        XCTAssertFalse(BookFormat.partial.contains("cbr"))
        XCTAssertTrue(BookFormat.supported.contains("rar"))
    }
}
