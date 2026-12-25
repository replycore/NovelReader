import XCTest
@testable import NovelReader

/// D-109：阅读页长按菜单第一项「从此处朗读」。
/// 段落长按取段首句、选字取选中文本所在句、
/// 被跳过段取其后第一句、匹配不到回退段首句。
final class Wave68ReadFromHereTests: XCTestCase {
    private let sentences = ["标题", "第一段第一句。", "第一段第二句。",
                             "第二段唯一句。", "第四段第一句。"]
    // 标题 -1；段 2 被按段过滤跳过，无句
    private let indices = [-1, 0, 0, 1, 3]

    func testParagraphStartsAtFirstSentence() {
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 0), 1)
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 1), 3)
    }

    func testSelectedTextLocatesSentence() {
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 0, selectedText: "第二句"), 2)
        // 选中跨整句（选中含句文本）同样命中
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 0,
            selectedText: "第一段第二句。还有下文"), 2)
    }

    func testSelectedNotFoundFallsBackToParagraphStart() {
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 0, selectedText: "不存在的词"), 1)
        // 单字选中不定位，回退段首
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 0, selectedText: "第"), 1)
    }

    func testSkippedParagraphTakesNextSentence() {
        XCTAssertEqual(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 2), 4)
    }

    func testBeyondLastParagraphReturnsNil() {
        XCTAssertNil(ReadFromHerePolicy.sentenceIndex(
            sentences: sentences, paragraphIndices: indices,
            paragraph: 9))
        XCTAssertNil(ReadFromHerePolicy.sentenceIndex(
            sentences: [], paragraphIndices: [], paragraph: 0))
    }
}
