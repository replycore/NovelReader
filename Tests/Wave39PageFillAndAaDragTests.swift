import XCTest
@testable import NovelReader

/// D-77：卷页跨页拆段填满页底 + Aa 面板拖拽高钳制
final class Wave39PageFillAndAaDragTests: XCTestCase {

    /// 假测高：每字 10pt（单调），剩余 55 装 5 字
    func testPrefixFittingCount() {
        let measure: (String) -> Double = { Double($0.count) * 10 }
        XCTAssertEqual(PagePaginator.prefixFittingCount(
            "一二三四五六七八", maxHeight: 55, measure: measure), 5)
        XCTAssertEqual(PagePaginator.prefixFittingCount(
            "一二三", maxHeight: 100, measure: measure), 3)
        XCTAssertEqual(PagePaginator.prefixFittingCount(
            "一二三", maxHeight: 5, measure: measure), 0)
        XCTAssertEqual(PagePaginator.prefixFittingCount(
            "", maxHeight: 100, measure: measure), 0)
        XCTAssertEqual(PagePaginator.prefixFittingCount(
            "一二三", maxHeight: 0, measure: measure), 0)
    }

    /// 拆段填满：页高 100、段高 60+60，整段装箱第二段
    /// 整段挪页留 40 空白；拆段后首块 40 填满、续块 20
    func testSplitFillsPageBottom() {
        let measure: (String) -> Double = { Double($0.count) * 10 }
        let second = String(repeating: "字", count: 6)
        let remaining = 100.0 - 60.0
        let count = PagePaginator.prefixFittingCount(
            second, maxHeight: remaining, measure: measure)
        XCTAssertEqual(count, 4)
        XCTAssertEqual(60 + measure(String(second.prefix(count))),
                       100, accuracy: 0.001)
    }

    func testAaPanelHeightClamp() {
        // 未拖过：统一紧凑高 308（D-115）
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 0, viewHeight: 800), 308)
        // 拖过用记住值，夹 300...85%
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 500, viewHeight: 800), 500)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 50, viewHeight: 800), 300)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 900, viewHeight: 800), 680)
    }
}
