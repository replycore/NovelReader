import XCTest
import ZIPFoundation
@testable import NovelReader

/// 第十波 D-48：DOCX/RTF/FB2/CHM 内嵌图、划线笔记、数据备份、
/// 按章睡眠。构造样本验证解析与纯逻辑；真机手势/文件导出不在此宣称。
final class Wave13NotesBackupTests: XCTestCase {

    /// 1x1 PNG（魔数判定与落盘用）
    private let pngBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII="
    private var pngData: Data { Data(base64Encoded: pngBase64)! }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: 标记提取与魔数

    func testExtractMarkersPositions() {
        let paragraphs = ["第一段", "\u{E000}a\u{E001}", "第二段\u{E000}b\u{E001}尾",
                          "\u{E000}missing\u{E001}"]
        let result = InlineImageExtractor.extractMarkers(
            paragraphs: paragraphs) { key in
            key == "missing" ? nil : "\(key).png"
        }
        XCTAssertEqual(result.paragraphs, ["第一段", "第二段尾"])
        XCTAssertEqual(result.inlineImages, [
            InlineImage(paragraphIndex: 1, fileName: "a.png"),
            InlineImage(paragraphIndex: 1, fileName: "b.png"),
        ])
    }

    func testImageExtensionMagic() {
        XCTAssertEqual(InlineImageExtractor.imageExtension(data: pngData), "png")
        XCTAssertEqual(InlineImageExtractor.imageExtension(
            data: Data([0xFF, 0xD8, 0xFF, 0xE0])), "jpg")
        // EMF 头（iType=1）判不出，调用方降级跳过
        XCTAssertNil(InlineImageExtractor.imageExtension(
            data: Data([0x01, 0x00, 0x00, 0x00])))
        XCTAssertNil(InlineImageExtractor.imageExtension(data: Data()))
    }

    // MARK: DOCX 内嵌图

    func testDOCXInlineImage() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("a.docx")
        let archive = try Archive(url: url, accessMode: .create)
        let document = """
        <?xml version="1.0"?><w:document xmlns:w="urn:x" xmlns:a="urn:a" xmlns:r="urn:r"><w:body>
        <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>第一章</w:t></w:r></w:p>
        <w:p><w:r><w:t>图前段。</w:t></w:r></w:p>
        <w:p><w:r><w:drawing><a:blip r:embed="rId5"/></w:drawing></w:r></w:p>
        <w:p><w:r><w:t>图后段。</w:t></w:r></w:p>
        <w:p><w:r><a:blip r:embed="rIdMissing"/></w:r></w:p>
        </w:body></w:document>
        """
        let rels = """
        <?xml version="1.0"?><Relationships xmlns="urn:rel">
        <Relationship Id="rId5" Type="urn:image" Target="media/image1.png"/>
        </Relationships>
        """
        for (path, data) in [("word/document.xml", Data(document.utf8)),
                             ("word/_rels/document.xml.rels", Data(rels.utf8)),
                             ("word/media/image1.png", pngData)] {
            try archive.addEntry(with: path, type: .file,
                                 uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<min(Int(position) + size, data.count))
            }
        }
        let book = try DOCXParser.parse(url: url, workDir: dir)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertEqual(book.chapters[0].paragraphs, ["图前段。", "图后段。"])
        XCTAssertEqual(book.chapters[0].inlineImages.count, 1)
        XCTAssertEqual(book.chapters[0].inlineImages[0].paragraphIndex, 1)
        let saved = dir.appendingPathComponent("images")
            .appendingPathComponent(book.chapters[0].inlineImages[0].fileName)
        XCTAssertEqual(try Data(contentsOf: saved), pngData)
    }

    // MARK: FB2 内嵌图

    func testFB2InlineImage() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("a.fb2")
        let fb2 = """
        <?xml version="1.0" encoding="utf-8"?>
        <FictionBook xmlns:l="urn:l">
        <description><title-info><book-title>雾桥</book-title></title-info></description>
        <body><section><title><p>第一章</p></title>
        <p>图前段。</p>
        <image l:href="#img1"/>
        <p>图后段。</p>
        <image l:href="#gone"/>
        </section></body>
        <binary id="img1" content-type="image/png">\(pngBase64)</binary>
        </FictionBook>
        """
        try Data(fb2.utf8).write(to: url)
        let book = try FB2Parser.parse(url: url, workDir: dir)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertEqual(book.chapters[0].paragraphs, ["图前段。", "图后段。"])
        XCTAssertEqual(book.chapters[0].inlineImages.count, 1)
        XCTAssertEqual(book.chapters[0].inlineImages[0].paragraphIndex, 1)
    }

    // MARK: RTF 内嵌图

    func testRTFPictHexAndShppictDedup() throws {
        let hex = pngData.map { String(format: "%02x", $0) }.joined()
        // shppict 新格式 + nonshppict 旧回退：只取一张，不重复
        let rtf = "{\\rtf1\\ansi\\ansicpg65001 第一段\\par "
            + "{\\*\\shppict{\\pict\\pngblip \(hex)}}"
            + "{\\nonshppict{\\pict\\pngblip \(hex)}}"
            + "\\par 第二段\\par}"
        let (text, images) = RTFParser.parseTextWithImages(Array(rtf.utf8))
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first, pngData)
        XCTAssertTrue(text.contains("\u{E000}0\u{E001}"))

        let dir = try tempDir()
        let url = dir.appendingPathComponent("a.rtf")
        try Data(rtf.utf8).write(to: url)
        let book = try RTFParser.parse(url: url, workDir: dir)
        let chapter = try XCTUnwrap(book.chapters.first)
        XCTAssertEqual(chapter.inlineImages.count, 1)
        XCTAssertTrue(chapter.paragraphs.contains { $0.contains("第一段") })
        XCTAssertTrue(chapter.paragraphs.contains { $0.contains("第二段") })
    }

    func testRTFPictBin() {
        var bytes = Array("{\\rtf1\\ansi\\ansicpg65001 {\\pict\\pngblip\\bin4 ".utf8)
        bytes += [0x89, 0x50, 0x4E, 0x47] // PNG 魔数，含非 ASCII 原始字节
        bytes += Array("}正文}".utf8)
        let (text, images) = RTFParser.parseTextWithImages(bytes)
        XCTAssertEqual(images, [Data([0x89, 0x50, 0x4E, 0x47])])
        XCTAssertTrue(text.contains("正文"))
    }

    // MARK: CHM 内嵌图（构造未压缩段）

    private func encint(_ value: Int) -> [UInt8] {
        var groups: [UInt8] = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            groups.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
            rest >>= 7
        }
        return groups
    }

    private func makeCHM(entries: [(name: String, data: Data)]) -> Data {
        // 内容区：各条目顺序拼接，offset 为相对内容区偏移
        var content = Data()
        var offsets: [Int] = []
        for entry in entries {
            offsets.append(content.count)
            content.append(entry.data)
        }
        // PMGL 块
        var pmgl: [UInt8] = Array("PMGL".utf8)
        pmgl += [0, 0, 0, 0] // freeSpace 占位后填
        pmgl += [0, 0, 0, 0] // 未知
        pmgl += [0xFF, 0xFF, 0xFF, 0xFF] // prev -1
        pmgl += [0xFF, 0xFF, 0xFF, 0xFF] // next -1
        for (index, entry) in entries.enumerated() {
            let name = Array(entry.name.utf8)
            pmgl += encint(name.count) + name
            pmgl += encint(0) + encint(offsets[index]) + encint(entry.data.count)
        }
        let chunkSize = 4096
        let freeSpace = chunkSize - pmgl.count
        pmgl[4] = UInt8(freeSpace & 0xFF)
        pmgl[5] = UInt8((freeSpace >> 8) & 0xFF)
        pmgl += [UInt8](repeating: 0, count: freeSpace)
        // ITSP 目录头 84 字节
        var itsp = [UInt8](repeating: 0, count: 84)
        itsp.replaceSubrange(0..<4, with: Array("ITSP".utf8))
        func put32(_ bytes: inout [UInt8], _ offset: Int, _ value: Int) {
            for i in 0..<4 { bytes[offset + i] = UInt8((value >> (8 * i)) & 0xFF) }
        }
        put32(&itsp, 16, chunkSize)
        put32(&itsp, 32, 0) // firstPMGL
        put32(&itsp, 36, 0) // lastPMGL
        put32(&itsp, 44, 1) // chunkCount
        // ITSF 头 96 字节
        var itsf = [UInt8](repeating: 0, count: 96)
        itsf.replaceSubrange(0..<4, with: Array("ITSF".utf8))
        func put64(_ bytes: inout [UInt8], _ offset: Int, _ value: Int) {
            for i in 0..<8 { bytes[offset + i] = UInt8((value >> (8 * i)) & 0xFF) }
        }
        put64(&itsf, 72, 96) // 目录偏移
        put64(&itsf, 88, 96 + 84 + chunkSize) // 内容偏移
        return Data(itsf) + Data(itsp) + Data(pmgl) + content
    }

    func testCHMInlineImageUncompressed() throws {
        let dir = try tempDir()
        let html = """
        <html><head><title>第一章</title></head><body>
        <p>图前段。</p><p><img src="images/pic.png"></p>
        <p>图后段。</p><p><img src="images/gone.png"></p>
        </body></html>
        """
        let data = makeCHM(entries: [
            ("/ch1.htm", Data(html.utf8)),
            ("/images/pic.png", pngData),
        ])
        let url = dir.appendingPathComponent("a.chm")
        try data.write(to: url)
        let book = try CHMParser.parse(url: url, workDir: dir)
        XCTAssertEqual(book.chapters.count, 1)
        XCTAssertEqual(book.chapters[0].paragraphs, ["图前段。", "图后段。"])
        XCTAssertEqual(book.chapters[0].inlineImages.count, 1)
        XCTAssertEqual(book.chapters[0].inlineImages[0].paragraphIndex, 1)
        let saved = dir.appendingPathComponent("images")
            .appendingPathComponent(book.chapters[0].inlineImages[0].fileName)
        XCTAssertEqual(try Data(contentsOf: saved), pngData)
    }

    // MARK: 划线笔记

    func testHighlightNoteMakeAndPosition() {
        let chapter = Chapter(index: 1, title: "第二章",
                              paragraphs: ["短段", String(repeating: "长", count: 300)])
        let bookID = UUID()
        let note = HighlightNote.make(bookID: bookID, chapter: chapter,
                                      paragraphIndex: 1, color: .green,
                                      note: "伏笔")
        XCTAssertEqual(note.excerpt.count, 200)
        XCTAssertEqual(note.color, .green)
        XCTAssertTrue(note.isSamePosition(bookID: bookID, chapterIndex: 1,
                                          paragraphIndex: 1))
        XCTAssertFalse(note.isSamePosition(bookID: bookID, chapterIndex: 1,
                                           paragraphIndex: 0))
        XCTAssertFalse(note.isSamePosition(bookID: UUID(), chapterIndex: 1,
                                           paragraphIndex: 1))
        // Codable 往返（settings.json 持久化）
        let decoded = try? JSONDecoder().decode(
            HighlightNote.self, from: JSONEncoder().encode(note))
        XCTAssertEqual(decoded, note)
    }

    // MARK: 备份逻辑

    func testBackupSanitizedTTS() {
        var settings = TTSSettings()
        settings.engine = .nrs
        settings.nrsConfigID = "secret-config"
        settings.voice = "zh-CN-YunxiNeural"
        let sanitized = BackupLogic.sanitizedTTS(settings)
        XCTAssertEqual(sanitized.engine, .azure)
        XCTAssertNil(sanitized.nrsConfigID)
        XCTAssertEqual(sanitized.voice, "zh-CN-YunxiNeural") // 非敏感项保留
    }

    func testBackupMergePlanAndPathSafety() {
        let existing = Book(title: "旧", author: "", format: "txt",
                            fileName: "original.txt", totalChapters: 1)
        let added = Book(title: "新", author: "", format: "epub",
                         fileName: "original.epub", totalChapters: 2)
        let plan = BackupLogic.mergePlan(existingIDs: [existing.id],
                                         backup: [existing, added])
        XCTAssertEqual(plan.overwrite.map(\.id), [existing.id])
        XCTAssertEqual(plan.added.map(\.id), [added.id])

        XCTAssertTrue(BackupLogic.isSafeEntryPath("backup.json"))
        XCTAssertTrue(BackupLogic.isSafeEntryPath(
            "Books/\(existing.id.uuidString)/original.txt"))
        XCTAssertTrue(BackupLogic.isSafeEntryPath("Fonts/a.ttf"))
        XCTAssertFalse(BackupLogic.isSafeEntryPath("../evil"))
        XCTAssertFalse(BackupLogic.isSafeEntryPath("Books/../../evil"))
        XCTAssertFalse(BackupLogic.isSafeEntryPath("/etc/passwd"))
        XCTAssertFalse(BackupLogic.isSafeEntryPath("Books/not-a-uuid/x.txt"))
        XCTAssertFalse(BackupLogic.isSafeEntryPath("Other/x.txt"))
    }

    func testBackupManifestRoundTripExcludesSecrets() throws {
        var manifest = BackupManifest()
        manifest.tts = BackupLogic.sanitizedTTS({
            var s = TTSSettings(); s.engine = .nrs; s.nrsConfigID = "tok"; return s
        }())
        manifest.notes = [HighlightNote.make(
            bookID: UUID(),
            chapter: Chapter(index: 0, title: "章", paragraphs: ["段"]),
            paragraphIndex: 0)]
        let data = try JSONEncoder().encode(manifest)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("authorization"))
        XCTAssertFalse(text.contains("tok"))
        let decoded = try JSONDecoder().decode(BackupManifest.self, from: data)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.notes.count, 1)
        let summary = BackupLogic.summary(manifest: decoded, existingIDs: [])
        XCTAssertTrue(summary.contains("不含 Azure 密钥"))
        XCTAssertTrue(summary.contains("同书以备份为准"))
    }

    // MARK: 按章睡眠

    func testSleepChapterPolicy() {
        XCTAssertNil(SleepChapterPolicy.initialRemaining(sleepChapters: 0))
        XCTAssertEqual(SleepChapterPolicy.initialRemaining(sleepChapters: 3), 3)
        // 未设按章停：跟随跨章连续
        XCTAssertTrue(SleepChapterPolicy.afterChapterFinished(
            remaining: nil, continuousEnabled: true, hasNext: true).shouldContinue)
        XCTAssertFalse(SleepChapterPolicy.afterChapterFinished(
            remaining: nil, continuousEnabled: false, hasNext: true).shouldContinue)
        // 设 3 章：续 2 次后停，即使跨章连续关也连播
        var step = SleepChapterPolicy.afterChapterFinished(
            remaining: 3, continuousEnabled: false, hasNext: true)
        XCTAssertTrue(step.shouldContinue); XCTAssertEqual(step.remaining, 2)
        step = SleepChapterPolicy.afterChapterFinished(
            remaining: step.remaining, continuousEnabled: false, hasNext: true)
        XCTAssertTrue(step.shouldContinue); XCTAssertEqual(step.remaining, 1)
        step = SleepChapterPolicy.afterChapterFinished(
            remaining: step.remaining, continuousEnabled: true, hasNext: true)
        XCTAssertFalse(step.shouldContinue)
        // 最后一章永远停
        XCTAssertFalse(SleepChapterPolicy.afterChapterFinished(
            remaining: 5, continuousEnabled: true, hasNext: false).shouldContinue)
    }

    func testTTSSettingsSleepChaptersCompatAndReset() throws {
        let old = Data(#"{"region":"eastus","sleepMinutes":30}"#.utf8)
        var decoded = try JSONDecoder().decode(TTSSettings.self, from: old)
        XCTAssertEqual(decoded.sleepChapters, 0)
        decoded.sleepChapters = 3
        let roundTrip = try JSONDecoder().decode(
            TTSSettings.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTrip.sleepChapters, 3)
        decoded.resetToDefaultsKeepingVoice()
        XCTAssertEqual(decoded.sleepChapters, 0)
        XCTAssertEqual(decoded.sleepMinutes, 0)
    }
}
