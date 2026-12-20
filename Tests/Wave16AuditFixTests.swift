import XCTest
@testable import NovelReader

/// 审计修复（第九至十二波攒批审计）：容错解码/区域白名单/
/// 文件名清洗/备份完整性/SSML 转义。
final class Wave16AuditFixTests: XCTestCase {

    func testUnknownEnumFallsBackNotWholePackage() throws {
        // 未来版本枚举值回退旧版：单字段回默认，整包不失败（H3）
        let json = """
        {"font":"未来字体","fontSize":999,"pageTurnMode":"未来模式",
         "brightness":5,"tapZoneRatio":2}
        """
        let settings = try JSONDecoder().decode(
            ReaderSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.font, ReaderSettings().font)
        XCTAssertEqual(settings.pageTurnMode, ReaderSettings().pageTurnMode)
        XCTAssertEqual(settings.fontSize, 40)      // 数值夹取
        XCTAssertEqual(settings.brightness, 1)
        XCTAssertEqual(settings.tapZoneRatio, 0.45, accuracy: 0.001)
    }

    func testInjectedRegionRejected() throws {
        // 备份注入 region 不得把密钥发往攻击者主机（B H-1）
        let json = #"{"region":"evil.example/x"}"#
        let settings = try JSONDecoder().decode(
            TTSSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.region, TTSSettings().region)
        var injected = TTSSettings()
        injected.region = "evil.example"
        XCTAssertEqual(BackupLogic.sanitizedTTS(injected).region,
                       TTSSettings().region)
        var legit = TTSSettings()
        legit.region = "eastus"
        XCTAssertEqual(BackupLogic.sanitizedTTS(legit).region, "eastus")
    }

    func testSafeBasename() {
        XCTAssertEqual(LibraryStore.safeBasename("custom-cover.jpg"),
                       "custom-cover.jpg")
        XCTAssertNil(LibraryStore.safeBasename("../../library.json"))
        XCTAssertNil(LibraryStore.safeBasename("../settings.json"))
        XCTAssertNil(LibraryStore.safeBasename(".hidden"))
        XCTAssertNil(LibraryStore.safeBasename(""))
        XCTAssertNil(LibraryStore.safeBasename("a/b.jpg"))
    }

    func testSynthesizedStructsTolerantDecode() throws {
        // 缺字段回默认（M9）：旧 JSON 加字段不整包失败
        let pauses = try JSONDecoder().decode(
            PauseSettings.self, from: Data(#"{"comma":42}"#.utf8))
        XCTAssertEqual(pauses.comma, 42)
        XCTAssertEqual(pauses.sentence, PauseSettings().sentence)
        let rule = try JSONDecoder().decode(
            FilterRule.self,
            from: Data(#"{"keyword":"x","action":"未来动作"}"#.utf8))
        XCTAssertFalse(rule.enabled)  // 未知动作禁用，不误删
        let group = try JSONDecoder().decode(
            BookGroup.self, from: Data(#"{"name":"武侠"}"#.utf8))
        XCTAssertEqual(group.name, "武侠")
        let log = try JSONDecoder().decode(
            DailyReadingLog.self, from: Data(#"{"dayKey":"2026-12-20"}"#.utf8))
        XCTAssertEqual(log.seconds, 0)
        let note = try JSONDecoder().decode(
            HighlightNote.self,
            from: Data(#"{"color":"紫","excerpt":"段"}"#.utf8))
        XCTAssertEqual(note.color, .yellow)
    }

    func testBackupMissingBookFiles() {
        var manifest = BackupManifest()
        let book = Book(title: "雾桥", author: "", format: "txt",
                        fileName: "original.txt", totalChapters: 1)
        manifest.books = [book]
        XCTAssertEqual(BackupLogic.missingBookFiles(
            manifest: manifest, entryPaths: ["backup.json"]), ["雾桥"])
        XCTAssertTrue(BackupLogic.missingBookFiles(
            manifest: manifest,
            entryPaths: ["Books/\(book.id.uuidString)/chapters.json"]).isEmpty)
    }

    func testSSMLVoiceNameEscaped() {
        var settings = TTSSettings()
        settings.customVoiceName = "x\"/><break time=\"9s"
        let ssml = SSMLBuilder.buildSentence("你好", settings: settings)
        XCTAssertFalse(ssml.contains("name=\"x\"/>"))
        XCTAssertTrue(ssml.contains("&quot;"))
    }

    func testExpiredCacheNotLoaded() throws {
        // 过期缓存不命中（M5）：写旧文件后 load 返回 nil 并删文件
        let key = "audit-test-\(UUID().uuidString)"
        TTSAudioCache.store(data: Data([1, 2, 3]), key: key, days: 7)
        let url = TTSAudioCache.directory
            .appendingPathComponent("\(key).mp3")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-8 * 86_400)],
            ofItemAtPath: url.path)
        XCTAssertNil(TTSAudioCache.load(key: key, days: 7))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
