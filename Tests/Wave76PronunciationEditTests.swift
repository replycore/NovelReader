import XCTest
@testable import NovelReader

/// D-117：已添加多音字规则点行修改
final class Wave76PronunciationEditTests: XCTestCase {
    func testEditPreservesIDEnabledAndBook() {
        let book = UUID(), other = UUID()
        let rule = PronunciationRule(
            character: "的", contextWord: "启国的",
            pinyin: "dē", scope: .book,
            bookID: other, enabled: false)
        let edited = rule.edited(
            character: "的", contextWord: "目的",
            pinyin: "dì", homophone: "地",
            scope: .book, currentBookID: book)
        XCTAssertEqual(edited.id, rule.id)
        XCTAssertFalse(edited.enabled)
        XCTAssertEqual(edited.bookID, other)
        XCTAssertEqual(edited.contextWord, "目的")
        XCTAssertEqual(edited.pinyin, "dì")
        XCTAssertEqual(edited.homophone, "地")
        XCTAssertTrue(edited.isValid)
    }

    func testEditScopeTransitions() {
        let book = UUID(), other = UUID()
        let all = PronunciationRule(
            character: "重", contextWord: "重复",
            pinyin: "chóng", scope: .allBooks)
        let toBook = all.edited(
            character: "重", contextWord: "重复",
            pinyin: "chóng", homophone: "",
            scope: .book, currentBookID: book)
        XCTAssertEqual(toBook.bookID, book)
        let mine = PronunciationRule(
            character: "行", contextWord: "银行",
            pinyin: "háng", scope: .book, bookID: other)
        let toAll = mine.edited(
            character: "行", contextWord: "银行",
            pinyin: "háng", homophone: "",
            scope: .allBooks, currentBookID: book)
        XCTAssertNil(toAll.bookID)
        XCTAssertTrue(toAll.applies(to: book))
    }

    func testEditedRuleDrivesSynthesisText() {
        let book = UUID()
        let rule = PronunciationRule(
            character: "的", contextWord: "启国的",
            pinyin: "dē", scope: .book, bookID: book)
        let edited = rule.edited(
            character: "的", contextWord: "目的",
            pinyin: "dì", homophone: "地",
            scope: .book, currentBookID: book)
        let hits = TextRuleEngine.pronunciationHits(
            "他的目的达到了", rules: [edited])
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.rule.pinyin, "dì")
        XCTAssertTrue(TextRuleEngine.pronunciationHits(
            "启国的", rules: [edited]).isEmpty)
    }
}
