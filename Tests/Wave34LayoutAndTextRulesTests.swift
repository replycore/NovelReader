import XCTest
@testable import NovelReader

/// D-71 阅读设置悬浮窗改版 + D-72 正文替换/读音/词典
final class Wave34LayoutAndTextRulesTests: XCTestCase {

    func testNewSettingsDefaultsAndOldJSON() throws {
        let d = ReaderSettings()
        XCTAssertEqual(d.layoutName, "简洁")
        XCTAssertTrue(d.statusBarAlwaysVisible)
        XCTAssertTrue(d.showChapterTitle)
        XCTAssertEqual(d.boldAmount, 0)
        XCTAssertEqual(d.pageLayoutMode, .single)
        XCTAssertTrue(d.landscapeAutoDoublePage)
        XCTAssertEqual(d.doublePageGap, 35)
        XCTAssertFalse(d.widgetTitleEnabled)
        XCTAssertEqual(d.widgetTitlePosition, .topLeading)
        let old = try JSONDecoder().decode(
            ReaderSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old, d)
    }

    func testNewSettingsRoundtripAndClamp() throws {
        var s = ReaderSettings()
        s.layoutName = "大字双页"
        s.titleAlignment = .center
        s.boldAmount = 0.5
        s.pageLayoutMode = .double
        s.widgetTitleEnabled = true
        s.widgetOffsetX = 10
        let decoded = try JSONDecoder().decode(
            ReaderSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
        let wild = try JSONDecoder().decode(
            ReaderSettings.self,
            from: Data(#"{"boldAmount":9,"doublePageGap":999,"widgetFontSize":99}"#.utf8))
        XCTAssertEqual(wild.boldAmount, 1)
        XCTAssertEqual(wild.doublePageGap, 80)
        XCTAssertEqual(wild.widgetFontSize, 24)
    }

    func testDraftSaveCancel() {
        var original = ReaderSettings()
        original.fontSize = 19
        var draft = ReaderSettingsDraft(original: original)
        XCTAssertFalse(draft.isDirty)
        draft.draft.fontSize = 24
        XCTAssertTrue(draft.isDirty)
        XCTAssertEqual(draft.savedSettings.fontSize, 24)
        XCTAssertEqual(draft.cancelledSettings.fontSize, 19)
    }

    func testDoublePagePolicy() {
        XCTAssertTrue(ReaderPageLayoutPolicy.isDoublePage(
            mode: .double, landscapeAutoDouble: false,
            isLandscape: false))
        XCTAssertTrue(ReaderPageLayoutPolicy.isDoublePage(
            mode: .single, landscapeAutoDouble: true,
            isLandscape: true))
        XCTAssertFalse(ReaderPageLayoutPolicy.isDoublePage(
            mode: .single, landscapeAutoDouble: true,
            isLandscape: false))
        XCTAssertFalse(ReaderPageLayoutPolicy.isDoublePage(
            mode: .single, landscapeAutoDouble: false,
            isLandscape: true))
        XCTAssertEqual(ReaderPageLayoutPolicy.columnWidth(
            viewWidth: 800, horizontalMargin: 20, gap: 40), 360)
        XCTAssertEqual(ReaderPageLayoutPolicy.leftColumnCount(
            paragraphLengths: [10, 10, 10, 10]), 2)
        XCTAssertEqual(ReaderPageLayoutPolicy.leftColumnCount(
            paragraphLengths: [100, 1, 1]), 1)
        XCTAssertEqual(ReaderPageLayoutPolicy.leftColumnCount(
            paragraphLengths: []), 0)
    }

    func testWidgetTitlePolicy() {
        XCTAssertNil(WidgetTitlePolicy.text(
            content: .chapterExceptFirstPage, bookTitle: "书",
            chapterTitle: "第一章", isFirstPage: true))
        XCTAssertEqual(WidgetTitlePolicy.text(
            content: .chapterExceptFirstPage, bookTitle: "书",
            chapterTitle: "第一章", isFirstPage: false), "第一章")
        XCTAssertEqual(WidgetTitlePolicy.text(
            content: .bookAndChapter, bookTitle: "书",
            chapterTitle: "第一章", isFirstPage: true), "书 · 第一章")
    }

    func testReplacementScopeAndOrder() {
        let bookA = UUID(), bookB = UUID()
        let rules = [
            TextReplacementRule(source: "甲", replacement: "乙",
                                scope: .book, bookID: bookA),
            TextReplacementRule(source: "丙", replacement: "丁",
                                scope: .allBooks, bookID: nil),
            TextReplacementRule(source: "戊", replacement: "己",
                                scope: .allBooks, bookID: nil,
                                enabled: false),
        ]
        XCTAssertEqual(TextRuleEngine.applyReplacements(
            "甲丙戊", rules: rules, bookID: bookA), "乙丁戊")
        XCTAssertEqual(TextRuleEngine.applyReplacements(
            "甲丙戊", rules: rules, bookID: bookB), "甲丁戊")
    }

    func testPronunciationPinyinAndImported() {
        XCTAssertEqual(TextRuleEngine.normalizedPinyin("Chong2"),
                       "chong2")
        XCTAssertEqual(TextRuleEngine.normalizedPinyin("lü4"), "lv4")
        XCTAssertNil(TextRuleEngine.normalizedPinyin("chong\"/>"))
        XCTAssertNil(TextRuleEngine.normalizedPinyin(""))
        let withHomophone = PronunciationRule(
            word: "重复", pinyin: "chong2 fu4", homophone: "虫复")
        let pinyinOnly = PronunciationRule(
            word: "银行", pinyin: "yin2 hang2")
        XCTAssertEqual(TextRuleEngine.applyForImportedEngine(
            "重复去银行", rules: [withHomophone, pinyinOnly]),
            "虫复去yin2 hang2")
    }

    func testSSMLPhonemeAnnotation() {
        let rule = PronunciationRule(word: "重复", pinyin: "chong2 fu4")
        let ssml = SSMLBuilder.buildSentence(
            "不要重复<重复>", settings: TTSSettings(),
            pronunciation: [rule])
        XCTAssertTrue(ssml.contains(
            "<phoneme alphabet=\"sapi\" ph=\"chong2 fu4\">重复</phoneme>"))
        XCTAssertTrue(ssml.contains("&lt;"))
        // 非法拼音不注入
        let bad = PronunciationRule(word: "重复", pinyin: "x\"/>")
        XCTAssertFalse(SSMLBuilder.buildSentence(
            "重复", settings: TTSSettings(), pronunciation: [bad])
            .contains("phoneme"))
    }

    func testRuleCodableRoundtrip() throws {
        let bookID = UUID()
        let replacement = TextReplacementRule(
            source: "甲", replacement: "乙", scope: .book,
            bookID: bookID)
        let pronunciation = PronunciationRule(
            word: "行", pinyin: "hang2", scope: .allBooks)
        XCTAssertEqual(try JSONDecoder().decode(
            TextReplacementRule.self,
            from: JSONEncoder().encode(replacement)), replacement)
        XCTAssertEqual(try JSONDecoder().decode(
            PronunciationRule.self,
            from: JSONEncoder().encode(pronunciation)), pronunciation)
    }
}
