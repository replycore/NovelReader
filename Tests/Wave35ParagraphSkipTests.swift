import XCTest
@testable import NovelReader

/// D-73 内容过滤器：按段跳过合成（段前/段后字句）
final class Wave35ParagraphSkipTests: XCTestCase {

    func testPrefixOnlySuffixOnlyBoth() {
        let author = "作者有话要说：今天三更，求月票！"
        XCTAssertTrue(ParagraphSkipEngine.matches(
            author, rule: ParagraphSkipRule(prefix: "作者有话要说")))
        XCTAssertFalse(ParagraphSkipEngine.matches(
            "正文里提到作者有话要说四个字。",
            rule: ParagraphSkipRule(prefix: "作者有话要说")))
        XCTAssertTrue(ParagraphSkipEngine.matches(
            author, rule: ParagraphSkipRule(suffix: "求月票！")))
        XCTAssertFalse(ParagraphSkipEngine.matches(
            author, rule: ParagraphSkipRule(suffix: "求推荐票！")))
        // 同填须都符合
        XCTAssertTrue(ParagraphSkipEngine.matches(
            author, rule: ParagraphSkipRule(
                prefix: "作者有话要说", suffix: "求月票！")))
        XCTAssertFalse(ParagraphSkipEngine.matches(
            author, rule: ParagraphSkipRule(
                prefix: "作者有话要说", suffix: "求推荐票！")))
        // 首尾空白先裁
        XCTAssertTrue(ParagraphSkipEngine.matches(
            "  作者有话要说：x \n",
            rule: ParagraphSkipRule(prefix: "作者有话要说")))
        // 两头都空无效、永不命中
        XCTAssertFalse(ParagraphSkipRule().isValid)
        XCTAssertFalse(ParagraphSkipEngine.matches(
            author, rule: ParagraphSkipRule()))
    }

    func testRegexAnchoredAndInvalid() {
        let rule = ParagraphSkipRule(
            prefix: "作者(有话|的话)要说", isRegex: true)
        XCTAssertTrue(ParagraphSkipEngine.matches(
            "作者的话要说：……", rule: rule))
        XCTAssertFalse(ParagraphSkipEngine.matches(
            "他说作者有话要说", rule: rule))
        let tail = ParagraphSkipRule(
            suffix: "求(月票|推荐)！", isRegex: true)
        XCTAssertTrue(ParagraphSkipEngine.matches(
            "三更，求推荐！", rule: tail))
        XCTAssertFalse(ParagraphSkipEngine.matches(
            "求月票！后面还有正文", rule: tail))
        // 段内换行 . 可跨（多行作者的话整段）
        XCTAssertTrue(ParagraphSkipEngine.matches(
            "作者有话要说\n第二行求月票",
            rule: ParagraphSkipRule(
                prefix: "作者有话要说.*求月票", isRegex: true)))
        // 坏正则无效不命中
        let bad = ParagraphSkipRule(prefix: "(", isRegex: true)
        XCTAssertFalse(bad.isValid)
        XCTAssertFalse(ParagraphSkipEngine.matches("(正文", rule: bad))
    }

    func testScopeHideAndTrial() {
        let bookA = UUID(), bookB = UUID()
        let paragraphs = ["正文一。", "作者有话要说：求票", "正文二。"]
        let bookRule = ParagraphSkipRule(
            prefix: "作者有话要说", scope: .book, bookID: bookA,
            hideInReading: true)
        let allRule = ParagraphSkipRule(
            suffix: "正文二。", scope: .allBooks)
        let a = ParagraphSkipEngine.skippedIndices(
            paragraphs: paragraphs,
            rules: [bookRule, allRule], bookID: bookA)
        XCTAssertEqual(a.skip, [1, 2])
        XCTAssertEqual(a.hide, [1])
        let b = ParagraphSkipEngine.skippedIndices(
            paragraphs: paragraphs,
            rules: [bookRule, allRule], bookID: bookB)
        XCTAssertEqual(b.skip, [2])
        XCTAssertTrue(b.hide.isEmpty)
        var disabled = bookRule
        disabled.enabled = false
        XCTAssertTrue(ParagraphSkipEngine.skippedIndices(
            paragraphs: paragraphs, rules: [disabled],
            bookID: bookA).skip.isEmpty)
        XCTAssertEqual(ParagraphSkipEngine.trialCount(
            paragraphs: paragraphs, rule: bookRule), 1)
    }

    func testSentencePlanSkipsParagraph() {
        let chapter = Chapter(
            index: 0, title: "第一章",
            paragraphs: ["桥洞里的灯还亮着。",
                         "作者有话要说：求月票！",
                         "远处有钟声。"])
        for prosody in [true, false] {
            var settings = TTSSettings()
            settings.prosody.enabled = prosody
            let plan = ChapterSentencePlanner.plan(
                chapter: chapter, settings: settings, rules: [],
                skippedParagraphs: [1])
            XCTAssertFalse(
                plan.sentences.contains { $0.contains("求月票") },
                "prosody=\(prosody) 跳过段不得进句计划")
            XCTAssertTrue(plan.sentences.contains {
                $0.contains("桥洞") })
            XCTAssertTrue(plan.sentences.contains {
                $0.contains("钟声") })
            // 段下标锚点不移位
            XCTAssertFalse(plan.paragraphIndices.contains(1))
            XCTAssertTrue(plan.paragraphIndices.contains(2))
            // 指纹随跳过集合变（预加载不误消费）
            XCTAssertNotEqual(
                plan.fingerprint,
                ChapterSentencePlanner.fingerprint(
                    chapter: chapter, settings: settings, rules: []))
        }
    }

    func testRuleCodableRoundtrip() throws {
        let rule = ParagraphSkipRule(
            prefix: "作者有话要说", suffix: "求月票",
            isRegex: true, scope: .allBooks, hideInReading: true)
        let decoded = try JSONDecoder().decode(
            ParagraphSkipRule.self,
            from: JSONEncoder().encode(rule))
        XCTAssertEqual(decoded, rule)
        XCTAssertTrue(rule.summary.contains("段前"))
        XCTAssertTrue(rule.summary.contains("正则"))
    }
}
