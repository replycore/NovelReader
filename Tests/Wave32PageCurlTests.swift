import XCTest
@testable import NovelReader

/// D-68 真仿真卷页：分页装箱/长段切分/页定位纯逻辑
/// （pageCurl 手势与背面透字靠真机清单）
final class Wave32PageCurlTests: XCTestCase {

    func testPackGreedyWithSpacing() {
        // 页高 100、间距 10：40+10+40=90 一页，第三项溢出
        XCTAssertEqual(PagePaginator.pack(
            heights: [40, 40, 40], pageHeight: 100, spacing: 10),
            [0..<2, 2..<3])
        XCTAssertEqual(PagePaginator.pack(
            heights: [], pageHeight: 100, spacing: 10), [])
    }

    func testPackOversizeItemOwnPage() {
        XCTAssertEqual(PagePaginator.pack(
            heights: [30, 250, 30], pageHeight: 100, spacing: 0),
            [0..<1, 1..<2, 2..<3])
    }

    func testSplitLongText() {
        XCTAssertEqual(PagePaginator.splitLongText("短", maxChars: 10), ["短"])
        let chunks = PagePaginator.splitLongText(
            String(repeating: "字", count: 25), maxChars: 10)
        XCTAssertEqual(chunks.map(\.count), [10, 10, 5])
        XCTAssertEqual(chunks.joined(), String(repeating: "字", count: 25))
    }

    func testPageIndexContainingParagraph() {
        let pages = [
            CurlPage(chapterIndex: 0, items: [
                CurlPageItem(chapterIndex: 0, paragraphIndex: -1,
                             text: "题", isChapterTitle: true),
                CurlPageItem(chapterIndex: 0, paragraphIndex: 0, text: "a")]),
            CurlPage(chapterIndex: 0, items: [
                CurlPageItem(chapterIndex: 0, paragraphIndex: 1, text: "b")]),
            CurlPage(chapterIndex: 1, items: [
                CurlPageItem(chapterIndex: 1, paragraphIndex: 0, text: "c")]),
        ]
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: 1), 1)
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 1, paragraph: 0), 2)
        // 段不存在回退同章最近页，不跨章乱跳
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: 99), 1)
        XCTAssertNil(PagePaginator.pageIndex(
            in: pages, chapter: 9, paragraph: 0))
    }
}
