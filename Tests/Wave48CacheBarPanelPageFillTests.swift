import XCTest
@testable import NovelReader

/// D-84：顶部缓存条取消（进度条移入悬浮窗展开
/// 面板）；展开面板估算收紧贴内容；页底空白根治
/// ——拆段门槛降至一整行、测高去逐段垫高、
/// 装箱余量 6→2。
final class Wave48CacheBarPanelPageFillTests: XCTestCase {

    func testSplitLineThresholdOneLine() {
        // 剩余恰一整行可拆；旧 1.5 行阈值在此整段
        // 下页，页底空一至一行半
        XCTAssertTrue(PagePaginator.canSplitLine(
            remaining: 36, lineHeight: 36))
        XCTAssertTrue(PagePaginator.canSplitLine(
            remaining: 50, lineHeight: 36))
        XCTAssertFalse(PagePaginator.canSplitLine(
            remaining: 35, lineHeight: 36))
        XCTAssertFalse(PagePaginator.canSplitLine(
            remaining: 0, lineHeight: 36))
    }

    func testUsableHeightMarginTwo() {
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 707, lineHeight: 36), 705)
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 90, lineHeight: 36), 100)
    }

    func testBallPanelEstimateTight() {
        // 旧估算 298/306 面板下半空白；新估算含
        // 缓存条行仍比旧小 50 以上
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: true), 244)
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: false), 249)
        XCTAssertLessThan(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: false), 260)
    }
}
