import XCTest
@testable import NovelReader

/// D-69 审计 D-68 卷页闭环：切块/标题锚点身份、安全边距、
/// 图片测高纯逻辑（按章缓存/图片预热靠真机清单）
final class Wave33AuditD69Tests: XCTestCase {

    private func item(_ para: Int, chunk: Int = 0,
                      title: Bool = false) -> CurlPageItem {
        CurlPageItem(chapterIndex: 0, paragraphIndex: para,
                     text: "x", isChapterTitle: title,
                     chunkIndex: chunk)
    }

    func testPageIndexChunkIdentity() {
        // 同段两切块跨页：锚 chunk 1 定位第二页，不回跳第一页
        let pages = [
            CurlPage(chapterIndex: 0, items: [item(3, chunk: 0)]),
            CurlPage(chapterIndex: 0, items: [item(3, chunk: 1),
                                              item(4)]),
        ]
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: 3, chunk: 1), 1)
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: 3, chunk: 0), 0)
        // 切块不存在回退同段页
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: 3, chunk: 9), 0)
    }

    func testPageIndexTitleAnchor() {
        // 标题独占页：锚段 -1 定位标题页，不被段 0 页吸走
        let pages = [
            CurlPage(chapterIndex: 0, items: [item(-1, title: true)]),
            CurlPage(chapterIndex: 0, items: [item(0), item(1)]),
        ]
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: -1), 0)
        XCTAssertEqual(PagePaginator.pageIndex(
            in: pages, chapter: 0, paragraph: 0), 1)
    }

    func testPageContainsAnyChunk() {
        let page = CurlPage(chapterIndex: 0,
                            items: [item(3, chunk: 1)])
        XCTAssertTrue(PagePaginator.pageContains(
            page, chapter: 0, paragraph: 3))
        XCTAssertFalse(PagePaginator.pageContains(
            page, chapter: 1, paragraph: 3))
        XCTAssertFalse(PagePaginator.pageContains(
            page, chapter: 0, paragraph: 4))
    }

    func testUsableHeightSafetyMargin() {
        // 预留 max(12, 0.6 行高)，下限 100
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 600, lineHeight: 30), 582)
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 600, lineHeight: 10), 588)
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 90, lineHeight: 30), 100)
    }

    func testImageHeightAspectCapFallback() {
        // 宽图按宽高比；高图封顶；尺寸未知保守估值
        XCTAssertEqual(PagePaginator.imageHeight(
            pixelWidth: 1000, pixelHeight: 500,
            textWidth: 300, maxHeight: 400), 150)
        XCTAssertEqual(PagePaginator.imageHeight(
            pixelWidth: 500, pixelHeight: 2000,
            textWidth: 300, maxHeight: 400), 400)
        XCTAssertEqual(PagePaginator.imageHeight(
            pixelWidth: 0, pixelHeight: 0,
            textWidth: 300, maxHeight: 400), 180)
    }
}
