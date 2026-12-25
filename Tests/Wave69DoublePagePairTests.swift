import XCTest
@testable import NovelReader

/// D-110：横屏双页文字截断+转竖屏仍双页。
/// 双页改按栏分页两两配对，栏界定死渲染分栏，
/// 每栏不超可用高；旋转尺寸同步靠顶层 geo+
/// 方向通知（真机验），此处锁配对纯逻辑。
final class Wave69DoublePagePairTests: XCTestCase {
    private func page(_ chapter: Int, _ paras: [Int]) -> CurlPage {
        CurlPage(chapterIndex: chapter, items: paras.map {
            CurlPageItem(chapterIndex: chapter,
                         paragraphIndex: $0, text: "段\($0)")
        })
    }

    func testPairsConsecutiveColumns() {
        let paired = PagePaginator.pairColumns([
            page(0, [0, 1]), page(0, [2]), page(0, [3, 4, 5]),
            page(0, [6])])
        XCTAssertEqual(paired.count, 2)
        XCTAssertEqual(paired[0].items.map(\.paragraphIndex),
                       [0, 1, 2])
        XCTAssertEqual(paired[0].columnBreak, 2)
        XCTAssertEqual(paired[1].items.map(\.paragraphIndex),
                       [3, 4, 5, 6])
        XCTAssertEqual(paired[1].columnBreak, 3)
    }

    func testOddLastPageRightColumnEmpty() {
        let paired = PagePaginator.pairColumns([
            page(1, [0]), page(1, [1]), page(1, [2, 3])])
        XCTAssertEqual(paired.count, 2)
        XCTAssertEqual(paired[1].items.map(\.paragraphIndex),
                       [2, 3])
        XCTAssertEqual(paired[1].columnBreak, 2)
        XCTAssertEqual(paired[1].chapterIndex, 1)
    }

    func testEmptyAndSingle() {
        XCTAssertTrue(PagePaginator.pairColumns([]).isEmpty)
        let paired = PagePaginator.pairColumns([page(0, [0])])
        XCTAssertEqual(paired.count, 1)
        XCTAssertEqual(paired[0].columnBreak, 1)
        XCTAssertEqual(paired[0].firstParagraph, 0)
    }
}
