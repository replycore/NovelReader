import XCTest
@testable import NovelReader

/// 第五波整合：DJVU 页面图像（JB2 掩膜 + FGbz + BG44 合成、DIRM 页序
/// 与共享字典 INCL）经 DJVUParser 落 PNG 页图（D-25）。
/// 向量为 DjVuLibre 工具真实样本原样 base64：color.djvu（cpaldjvu 造，
/// 208×110，Sjbz+FGbz 4 色+BG44）、bundled.djvu（djvm 打包双页共享
/// Djbz 字典+INCL）。Python 原型已对同样本逐像素验证（JB2 掩膜/FGbz
/// 上色/IW44 均 0 差异）；Swift 整合未编译，待 CI/真机销账。
final class Wave5DJVUIntegrationTests: XCTestCase {

    private func tempBook(_ base64: String) throws -> (url: URL, workDir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("djvu-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("book.djvu")
        try Data(base64Encoded: base64)!.write(to: url)
        return (url, dir)
    }

    func testColorPageRendersPNG() throws {
        let (url, workDir) = try tempBook(Self.colorPage)
        let book = try DJVUParser.parse(url: url, workDir: workDir)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertEqual(book.chapters[0].imageNames, ["0000.png"])
        let png = workDir.appendingPathComponent("pages/0000.png")
        let data = try Data(contentsOf: png)
        XCTAssertEqual(Array(data.prefix(8)),
                       [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertGreaterThan(data.count, 100)
    }

    func testBundledSharedDictionaryTwoPages() throws {
        let (url, workDir) = try tempBook(Self.bundled)
        let book = try DJVUParser.parse(url: url, workDir: workDir)
        XCTAssertEqual(book.chapters.count, 2)
        XCTAssertEqual(book.chapters.map(\.imageNames), [["0000.png"], ["0001.png"]])
        for name in ["0000.png", "0001.png"] {
            let data = try Data(contentsOf: workDir.appendingPathComponent("pages/\(name)"))
            XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        }
    }

    func testUnsupportedLayerWithoutTextThrows() throws {
        // 构造只有 BGjp 层、无文本的单页：明确报错不假装渲染
        func chunk(_ id: String, _ body: [UInt8]) -> [UInt8] {
            var out = Array(id.utf8)
            let n = body.count
            out += [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF),
                    UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] + body
            if n % 2 == 1 { out.append(0) }
            return out
        }
        let info: [UInt8] = [0, 100, 0, 80, 24, 0, 44, 1, 22, 1]
        let body = Array("DJVU".utf8) + chunk("INFO", info) + chunk("BGjp", [0xFF, 0xD8, 0xFF, 0xD9])
        var file = Array("AT&TFORM".utf8)
        let n = body.count
        file += [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF),
                 UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] + body
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("djvu-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("bgjp.djvu")
        try Data(file).write(to: url)
        XCTAssertThrowsError(try DJVUParser.parse(url: url, workDir: dir)) { error in
            guard case ParseError.unsupportedFeature(let detail) = error else {
                return XCTFail("应为 unsupportedFeature，实际 \(error)")
            }
            XCTAssertTrue(detail.contains("BGjp"))
        }
    }

    private static let colorPage =
        "QVQmVEZPUk0AAADlREpWVUlORk8AAAAKANAAbhgAZAAWAVNqYnoAAACFgK69b751XR+4nhWu4HUf" +
        "ly90f5KowC4MJtMZxutOUi1XJP6/hL60DRE96j5X4u4Jd/l5siCKDEmlk4W4q5FFhV1hIMefw15U" +
        "tsQTAtyGGISOoCHKDRTMAZQcxGLnLuNTtFHXDXZUVEvhvOXFbp22K4YooXBIDfFLV54+6Dh+udH1" +
        "H6KltABGR2J6AAAAHoAABP8AAAAA/wCgAP///wAAFv//0u6hlC/jKcMrgUJHNDQAAAATAGEBAgAS" +
        "AAqK5uGxN9l/KoqnJw=="

    private static let bundled =
        "QVQmVEZPUk0AAAG8REpWTURJUk0AAAA1gQADAAAATgAAAJAAAAEs///Tv4of+5sBPC4JQDkAhaoW" +
        "1iiYfcoAzt/vzW4r1LgG8A5GfX8ARk9STQAAADpESlZJRGpiegAAAC7nCHpUPL6yT3VsOwR7dU8G" +
        "MMUonPecTGWxs/SxNGA7mwmTk5j/AAAAAAAAAP//Rk9STQAAAJRESlZVSU5GTwAAAAoAjABaGAAB" +
        "LBYBSU5DTAAAAAxkaWN0MDAwMS5pZmZTamJ6AAAAYhTgCMGA0CM4p8ixMNI5KQtle2DFkVtl6yT3" +
        "R8A7G997kllPFGGjYW27e/qKa9KUC6jcc1TW724c9z5hBR7sG3/onGu9B953Y1iYt5Fr1An1sb8P" +
        "jPFnvW6HwAAAAAAAAP//Rk9STQAAAJRESlZVSU5GTwAAAAoAjABaGAABLBYBSU5DTAAAAAxkaWN0" +
        "MDAwMS5pZmZTamJ6AAAAYhTgCMGA0CM4p8ixMNI5KQtle2DFkVtl6yT3R8A7G997kllPFGGjYW27" +
        "e/qKa9KUC6jcc1TW724c9z5hBR7sG3/onGu9B953Y1iYt5Fr1An1sb8PjPFnvW6HwAAAAAAAAP//"
}
