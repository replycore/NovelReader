import XCTest
@testable import NovelReader

/// D-119：长按选字浮动工具条——定位夹取、划线样式
/// 选中范围、旧笔记 JSON 兼容。
final class Wave78SelectionToolbarTests: XCTestCase {
    func testToolbarBelowSelectionWhenSpace() {
        let center = SelectionToolbarPolicy.center(
            selectionRect: CGRect(x: 100, y: 200, width: 80, height: 30),
            screen: CGSize(width: 390, height: 800), toolbarWidth: 360)
        XCTAssertGreaterThan(center.y, 230)
        // 选区中心 140，工具条宽 360 夹边距 8：中心夹到 188
        XCTAssertEqual(center.x, 188, accuracy: 0.5)
    }

    func testToolbarAboveWhenNearBottomAndClamped() {
        let center = SelectionToolbarPolicy.center(
            selectionRect: CGRect(x: 0, y: 740, width: 40, height: 30),
            screen: CGSize(width: 390, height: 800), toolbarWidth: 360)
        XCTAssertLessThan(center.y, 740)
        XCTAssertGreaterThanOrEqual(center.x, 188)
    }

    func testStyleRangeSelectedOnlyAndFallback() {
        let range = SelectionToolbarPolicy.styleRange(
            selectedText: "教会", in: "“教会内部所使用”")
        XCTAssertEqual(range.location, 1)
        XCTAssertEqual(range.length, 2)
        let fallback = SelectionToolbarPolicy.styleRange(
            selectedText: "不存在", in: "正文")
        XCTAssertEqual(fallback.location, 0)
        XCTAssertEqual(fallback.length, 2)
        let legacy = SelectionToolbarPolicy.styleRange(
            selectedText: nil, in: "正文")
        XCTAssertEqual(legacy.length, 2)
    }

    func testOldNoteJSONDefaultsHighlightWholeParagraph() throws {
        let json = """
        {"id":"\(UUID().uuidString)","bookID":"\(UUID().uuidString)",
         "chapterIndex":0,"paragraphIndex":1,"chapterTitle":"章",
         "excerpt":"段","color":"黄","note":"","isFavorite":false,
         "hasHighlight":true}
        """
        let note = try JSONDecoder().decode(
            HighlightNote.self, from: Data(json.utf8))
        XCTAssertEqual(note.style, .highlight)
        XCTAssertNil(note.selectedText)
    }

    func testStyleRoundtrip() throws {
        var note = HighlightNote(
            bookID: UUID(), chapterIndex: 0, paragraphIndex: 0,
            chapterTitle: "章", excerpt: "段")
        note.style = .dashed
        note.selectedText = "选中"
        let data = try JSONEncoder().encode(note)
        let back = try JSONDecoder().decode(
            HighlightNote.self, from: data)
        XCTAssertEqual(back.style, .dashed)
        XCTAssertEqual(back.selectedText, "选中")
    }
}
