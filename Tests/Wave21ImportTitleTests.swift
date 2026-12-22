import XCTest
import ZIPFoundation
@testable import NovelReader

/// D-57 导入书名回落：导入管线把原文件拷贝改名为
/// original.<ext> 后解析，无元数据格式书名曾全是
/// "original"。此处走 prepareImportBook 真管线验证
/// 各格式无元数据回落源文件名、元数据优先。
final class Wave21ImportTitleTests: XCTestCase {

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 源文件落临时目录后走导入准备管线，返回入架书名
    private func importedTitle(name: String, data: Data) throws -> String {
        let dir = try tempDir()
        let source = dir.appendingPathComponent(name)
        try data.write(to: source)
        let booksDir = dir.appendingPathComponent("Books", isDirectory: true)
        let book = try LibraryStore.prepareImportBook(
            from: source, booksDir: booksDir)
        return book.title
    }

    private func zipData(entries: [(String, Data)],
                         name: String) throws -> Data {
        let dir = try tempDir()
        let url = dir.appendingPathComponent(name)
        let archive = try Archive(url: url, accessMode: .create)
        for (path, content) in entries {
            try archive.addEntry(
                with: path, type: .file,
                uncompressedSize: Int64(content.count)) { pos, size in
                content.subdata(in: Int(pos)..<Int(pos) + size)
            }
        }
        return try Data(contentsOf: url)
    }

    func testTXTImportTitleFromFileName() throws {
        let title = try importedTitle(
            name: "雾桥夜话.txt",
            data: Data("第一章 桥\n灯还亮着。".utf8))
        XCTAssertEqual(title, "雾桥夜话")
    }

    func testHTMLWithoutTitleFallsBackToFileName() throws {
        let title = try importedTitle(
            name: "无题网页.html",
            data: Data("<html><body><p>正文一段。</p></body></html>".utf8))
        XCTAssertEqual(title, "无题网页")
    }

    func testHTMLTitleMetadataWins() throws {
        let title = try importedTitle(
            name: "文件名.html",
            data: Data(("<html><head><title>元数据书名</title></head>"
                        + "<body><p>正文。</p></body></html>").utf8))
        XCTAssertEqual(title, "元数据书名")
    }

    func testRTFImportTitleFromFileName() throws {
        let rtf = "{\\rtf1\\ansi 第一章\\par 正文一段。}"
        let title = try importedTitle(
            name: "讲义.rtf", data: Data(rtf.utf8))
        XCTAssertEqual(title, "讲义")
    }

    func testFB2WithoutBookTitleFallsBackToFileName() throws {
        let fb2 = """
        <?xml version="1.0" encoding="utf-8"?>
        <FictionBook><description><title-info></title-info></description>
        <body><section><title><p>第一章</p></title><p>正文。</p></section></body>
        </FictionBook>
        """
        let title = try importedTitle(
            name: "俄文小说.fb2", data: Data(fb2.utf8))
        XCTAssertEqual(title, "俄文小说")
    }

    func testEPUBEmptyDcTitleFallsBackToFileName() throws {
        let data = try zipData(entries: [
            ("META-INF/container.xml", Data(
                "<container><rootfiles><rootfile full-path=\"content.opf\"/></rootfiles></container>".utf8)),
            ("content.opf", Data(
                ("<package><metadata><dc:title>  </dc:title></metadata>"
                 + "<manifest><item id=\"c1\" href=\"c1.xhtml\"/></manifest>"
                 + "<spine><itemref idref=\"c1\"/></spine></package>").utf8)),
            ("c1.xhtml", Data(
                "<html><body><h1>第一章</h1><p>正文。</p></body></html>".utf8)),
        ], name: "空标题书.epub")
        XCTAssertEqual(try importedTitle(name: "空标题书.epub", data: data),
                       "空标题书")
    }

    func testDOCXWithoutCoreTitleFallsBackToFileName() throws {
        let document = """
        <?xml version="1.0"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
        <w:body><w:p><w:r><w:t>正文一段。</w:t></w:r></w:p></w:body></w:document>
        """
        let data = try zipData(entries: [
            ("word/document.xml", Data(document.utf8)),
        ], name: "会议纪要.docx")
        XCTAssertEqual(try importedTitle(name: "会议纪要.docx", data: data),
                       "会议纪要")
    }

    func testCBZImportTitleFromFileName() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let data = try zipData(entries: [("001.jpg", jpeg)],
                               name: "漫画第一卷.cbz")
        XCTAssertEqual(try importedTitle(name: "漫画第一卷.cbz", data: data),
                       "漫画第一卷")
    }

    /// ZIP 容器内书：条目名即源文件名，逐本回落条目基名
    func testZIPContainerInnerBookTitleFromEntryName() throws {
        let inner = Data("第一章 桥\n灯还亮着。".utf8)
        let data = try zipData(entries: [("内层小说.txt", inner)],
                               name: "合集.zip")
        let dir = try tempDir()
        let source = dir.appendingPathComponent("合集.zip")
        try data.write(to: source)
        let outcome = try LibraryStore.prepareImportBooks(
            from: source,
            booksDir: dir.appendingPathComponent("Books", isDirectory: true))
        XCTAssertEqual(outcome.books.map(\.title), ["内层小说"])
    }

    func testNormalizedTitle() {
        XCTAssertNil(BookParser.normalizedTitle(nil))
        XCTAssertNil(BookParser.normalizedTitle(""))
        XCTAssertNil(BookParser.normalizedTitle("  \n "))
        XCTAssertEqual(BookParser.normalizedTitle("  书名 "), "书名")
    }
}
