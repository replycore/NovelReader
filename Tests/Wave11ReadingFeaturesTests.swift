import XCTest
import ZIPFoundation
@testable import NovelReader

/// 第九波 D-46：跨章连续/书签/全文搜索/EPUB·MOBI 内嵌图/阅读统计。
/// 真机验收（翻章同步、图片放大、计时落盘）不在此宣称。
final class Wave11ReadingFeaturesTests: XCTestCase {

    // MARK: 跨章连续朗读策略

    func testContinuousNextIndex() {
        XCTAssertEqual(ContinuousChapterPolicy.nextIndex(
            current: 0, chapterCount: 3, enabled: true), 1)
        XCTAssertNil(ContinuousChapterPolicy.nextIndex(
            current: 2, chapterCount: 3, enabled: true)) // 最后一章停
        XCTAssertNil(ContinuousChapterPolicy.nextIndex(
            current: 0, chapterCount: 3, enabled: false)) // 开关关
        XCTAssertNil(ContinuousChapterPolicy.nextIndex(
            current: 0, chapterCount: 1, enabled: true))
    }

    func testContinuousPauseMs() {
        var settings = TTSSettings()
        XCTAssertTrue(settings.continuousChapter) // 默认开
        XCTAssertEqual(ContinuousChapterPolicy.pauseMs(settings: settings), 1500)
        settings.prosody.chapterPause = 2000
        XCTAssertEqual(ContinuousChapterPolicy.pauseMs(settings: settings), 2000)
        settings.prosody.strategy = .native
        XCTAssertEqual(ContinuousChapterPolicy.pauseMs(settings: settings), 0)
        settings.prosody.enabled = false
        XCTAssertEqual(ContinuousChapterPolicy.pauseMs(settings: settings), 1500)
    }

    func testTTSSettingsOldJSONDefaultsContinuous() throws {
        let old = Data(#"{"region":"eastus"}"#.utf8)
        let decoded = try JSONDecoder().decode(TTSSettings.self, from: old)
        XCTAssertTrue(decoded.continuousChapter)
        let roundTrip = try JSONDecoder().decode(
            TTSSettings.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTrip, decoded)
    }

    // MARK: 书签

    func testBookmarkMakeExcerptAndIsolationFields() {
        let chapter = Chapter(index: 2, title: "第三章",
                              paragraphs: ["第一段", String(repeating: "长", count: 80)])
        let bookID = UUID()
        let bookmark = Bookmark.make(bookID: bookID, chapter: chapter,
                                     paragraphIndex: 1)
        XCTAssertEqual(bookmark.bookID, bookID)
        XCTAssertEqual(bookmark.chapterIndex, 2)
        XCTAssertEqual(bookmark.paragraphIndex, 1)
        XCTAssertEqual(bookmark.chapterTitle, "第三章")
        XCTAssertEqual(bookmark.excerpt.count, 60)
        // 越界段落不崩，摘录为空
        let edge = Bookmark.make(bookID: bookID, chapter: chapter,
                                 paragraphIndex: 99)
        XCTAssertEqual(edge.excerpt, "")
    }

    // MARK: 全文搜索

    private var searchChapters: [Chapter] {
        [Chapter(index: 0, title: "第一章",
                 paragraphs: ["雾桥上灯还亮着，Hello 世界。", "没有命中。"]),
         Chapter(index: 1, title: "第二章",
                 paragraphs: ["hello 又出现，雾桥雾桥。"])]
    }

    func testBookSearchCaseInsensitiveAndContext() {
        let hits = BookSearch.search(chapters: searchChapters, query: "HELLO")
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[0].chapterIndex, 0)
        XCTAssertEqual(hits[0].paragraphIndex, 0)
        XCTAssertEqual(hits[1].chapterTitle, "第二章")
        // 摘录含命中且偏移指向命中处
        let excerpt = Array(hits[0].excerpt)
        let matched = String(excerpt[hits[0].matchOffsetInExcerpt
            ..< hits[0].matchOffsetInExcerpt + hits[0].matchLength])
        XCTAssertEqual(matched, "Hello")
    }

    func testBookSearchMultipleHitsSameParagraphAndLimit() {
        let hits = BookSearch.search(chapters: searchChapters, query: "雾桥")
        XCTAssertEqual(hits.count, 3) // 第一段 1 + 第二章同段 2
        let limited = BookSearch.search(chapters: searchChapters,
                                        query: "雾桥", limit: 2)
        XCTAssertEqual(limited.count, 2)
        XCTAssertTrue(BookSearch.search(chapters: searchChapters,
                                        query: "  ").isEmpty)
        XCTAssertTrue(BookSearch.search(chapters: searchChapters,
                                        query: "不存在").isEmpty)
    }

    // MARK: 阅读统计

    func testReadingTimeAccumulatorIdleCap() {
        var acc = ReadingTimeAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        acc.interact(at: t0)
        XCTAssertEqual(acc.tick(now: t0.addingTimeInterval(60),
                                isActive: true), 60)
        // 无操作超过 120 秒：只计到操作后 120 秒为止
        XCTAssertEqual(acc.tick(now: t0.addingTimeInterval(600),
                                isActive: true), 60)
        XCTAssertEqual(acc.tick(now: t0.addingTimeInterval(700),
                                isActive: true), 0)
        // 后台不计；回前台操作后恢复
        acc.interact(at: t0.addingTimeInterval(700))
        XCTAssertEqual(acc.tick(now: t0.addingTimeInterval(760),
                                isActive: false), 0)
        acc.interact(at: t0.addingTimeInterval(760))
        XCTAssertEqual(acc.tick(now: t0.addingTimeInterval(790),
                                isActive: true), 30)
        XCTAssertEqual(acc.creditedSeconds, 150)
    }

    func testReadingStatsFormat() {
        XCTAssertEqual(ReadingStatsFormat.duration(seconds: 30), "不足 1 分钟")
        XCTAssertEqual(ReadingStatsFormat.duration(seconds: 600), "10 分钟")
        XCTAssertEqual(ReadingStatsFormat.duration(seconds: 3900), "1 小时 5 分")
        XCTAssertEqual(ReadingStatsFormat.characters(500), "500 字")
        XCTAssertEqual(ReadingStatsFormat.characters(25_000), "2.5 万字")
    }

    func testBookAndChapterOldJSONCompatibility() throws {
        let oldBook = Data(#"""
        {"id":"00000000-0000-0000-0000-000000000001","title":"旧书",
         "author":"","format":"txt","fileName":"original.txt",
         "totalChapters":3}
        """#.utf8)
        let book = try JSONDecoder().decode(Book.self, from: oldBook)
        XCTAssertEqual(book.readingSeconds, 0)
        XCTAssertEqual(book.totalCharacters, 0)
        let oldChapter = Data(#"""
        {"index":0,"title":"第一章","paragraphs":["正文"]}
        """#.utf8)
        let chapter = try JSONDecoder().decode(Chapter.self, from: oldChapter)
        XCTAssertTrue(chapter.inlineImages.isEmpty)
        XCTAssertTrue(chapter.imageNames.isEmpty)
    }

    // MARK: 内嵌图提取（纯逻辑）

    func testInlineImageExtractorPositions() {
        let html = "<p>第一段</p><p><img src=\"a.jpg\"/></p>"
            + "<p>第二段<img src=\"b.png\"/>尾巴</p><img src=\"c.gif\"/>"
        let split = InlineImageExtractor.split(html: html) { src in
            "saved-\(src)"
        }
        XCTAssertEqual(split.paragraphs, ["第一段", "第二段", "尾巴"])
        XCTAssertEqual(split.inlineImages, [
            InlineImage(paragraphIndex: 1, fileName: "saved-a.jpg"),
            InlineImage(paragraphIndex: 2, fileName: "saved-b.png"),
            InlineImage(paragraphIndex: 3, fileName: "saved-c.gif"),
        ])
        // 无图文档与原段落抽取一致；映射不到的图跳过
        let plain = InlineImageExtractor.split(html: "<p>只有文字</p>") { _ in nil }
        XCTAssertEqual(plain.paragraphs, ["只有文字"])
        XCTAssertTrue(plain.inlineImages.isEmpty)
        let missing = InlineImageExtractor.split(
            html: "<p>文</p><img src=\"x.jpg\"/>") { _ in nil }
        XCTAssertEqual(missing.paragraphs, ["文"])
        XCTAssertTrue(missing.inlineImages.isEmpty)
    }

    func testInlineImageResolveRelative() {
        XCTAssertEqual(InlineImageExtractor.resolveRelative(
            baseDir: "OEBPS/Text", src: "../Images/a.jpg"), "OEBPS/Images/a.jpg")
        XCTAssertEqual(InlineImageExtractor.resolveRelative(
            baseDir: "OEBPS", src: "./images/b%20c.png"), "OEBPS/images/b c.png")
        XCTAssertEqual(InlineImageExtractor.resolveRelative(
            baseDir: "", src: "a.jpg"), "a.jpg")
    }

    // MARK: EPUB 内嵌图落盘

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir,
                                                withIntermediateDirectories: true)
        return dir
    }

    func testEPUBInlineImagesExtracted() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("book.epub")
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ path: String, _ content: Data) throws {
            try archive.addEntry(with: path, type: .file,
                                 uncompressedSize: Int64(content.count)) { pos, size in
                content.subdata(in: Int(pos)..<Int(pos) + size)
            }
        }
        try add("META-INF/container.xml", Data(#"""
        <?xml version="1.0"?><container><rootfiles>
        <rootfile full-path="OEBPS/content.opf"/></rootfiles></container>
        """#.utf8))
        try add("OEBPS/content.opf", Data(#"""
        <?xml version="1.0"?><package><metadata>
        <dc:title>图文书</dc:title><dc:creator>作者</dc:creator></metadata>
        <manifest><item id="c1" href="Text/c1.xhtml"/>
        <item id="img" href="Images/pic.jpg"/></manifest>
        <spine><itemref idref="c1"/></spine></package>
        """#.utf8))
        try add("OEBPS/Text/c1.xhtml", Data(#"""
        <html><body><h1>第一章</h1><p>图前一段。</p>
        <p><img src="../Images/pic.jpg"/></p><p>图后一段。</p></body></html>
        """#.utf8))
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        try add("OEBPS/Images/pic.jpg", jpeg)

        let workDir = dir.appendingPathComponent("work", isDirectory: true)
        let book = try EPUBParser.parse(url: url, workDir: workDir)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertEqual(book.chapters[0].paragraphs, ["图前一段。", "图后一段。"])
        XCTAssertEqual(book.chapters[0].inlineImages.count, 1)
        let image = try XCTUnwrap(book.chapters[0].inlineImages.first)
        XCTAssertEqual(image.paragraphIndex, 1)
        let saved = workDir.appendingPathComponent("images")
            .appendingPathComponent(image.fileName)
        XCTAssertEqual(try Data(contentsOf: saved), jpeg)
    }

    func testEPUBWithoutImagesUnaffected() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("plain.epub")
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ path: String, _ text: String) throws {
            let content = Data(text.utf8)
            try archive.addEntry(with: path, type: .file,
                                 uncompressedSize: Int64(content.count)) { pos, size in
                content.subdata(in: Int(pos)..<Int(pos) + size)
            }
        }
        try add("META-INF/container.xml",
                "<container><rootfiles><rootfile full-path=\"content.opf\"/></rootfiles></container>")
        try add("content.opf",
                "<package><metadata><dc:title>纯文本</dc:title></metadata>"
                + "<manifest><item id=\"c1\" href=\"c1.xhtml\"/></manifest>"
                + "<spine><itemref idref=\"c1\"/></spine></package>")
        try add("c1.xhtml", "<html><body><h1>第一章</h1><p>正文。</p></body></html>")
        let book = try EPUBParser.parse(url: url, workDir: dir)
        XCTAssertEqual(book.chapters[0].paragraphs, ["正文。"])
        XCTAssertTrue(book.chapters[0].inlineImages.isEmpty)
    }

    // MARK: MOBI recindex 内嵌图

    private func be16(_ v: Int) -> [UInt8] {
        [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }
    private func be32(_ v: Int) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF),
         UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    func testMOBIRecindexImageExtracted() throws {
        let html = "<html><body><h1>第一章</h1><p>图前。</p>"
            + "<img recindex=\"00001\"/><p>图后。</p></body></html>"
        let textBytes = Array(html.utf8)
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 9, 9]
        let headerLength = 232
        var record0 = be16(1) + be16(0) + be32(textBytes.count)
            + be16(1) + be16(4096) + be16(0) + be16(0)
        var mobi = [UInt8](repeating: 0, count: headerLength)
        mobi.replaceSubrange(0..<4, with: Array("MOBI".utf8))
        mobi.replaceSubrange(4..<8, with: be32(headerLength))
        mobi.replaceSubrange(12..<16, with: be32(65001))
        // firstImageIndex 在记录 0 偏移 108 = MOBI 头内 92；
        // 文本记录 1 条，图片记录紧随其后为记录 2
        mobi.replaceSubrange(92..<96, with: be32(2))
        record0 += mobi
        let records = [record0, textBytes, jpeg]
        var pdb = [UInt8](repeating: 0, count: 78)
        pdb.replaceSubrange(76..<78, with: be16(records.count))
        var offset = 78 + records.count * 8
        var entries: [UInt8] = []
        for record in records {
            entries += be32(offset) + [0, 0, 0, 0]
            offset += record.count
        }
        let data = Data(pdb + entries + records.flatMap { $0 })
        let dir = try tempDir()
        let url = dir.appendingPathComponent("a.mobi")
        try data.write(to: url)
        let workDir = dir.appendingPathComponent("work", isDirectory: true)
        let book = try MOBIParser.parse(url: url, workDir: workDir)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertEqual(book.chapters[0].paragraphs, ["图前。", "图后。"])
        let image = try XCTUnwrap(book.chapters[0].inlineImages.first)
        XCTAssertEqual(image.paragraphIndex, 1)
        XCTAssertTrue(image.fileName.hasSuffix(".jpg"))
        let saved = workDir.appendingPathComponent("images")
            .appendingPathComponent(image.fileName)
        XCTAssertEqual(try Data(contentsOf: saved), Data(jpeg))
    }
}
