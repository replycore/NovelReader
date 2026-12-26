import XCTest
@testable import NovelReader

/// D-106/D-115：阅读底栏菜单统一紧凑高 308
/// （睡眠口径），上拉临时展开。
final class Wave65BottomSheetCompactTests: XCTestCase {
    func testBottomMenuUnifiedCompactHeight() {
        XCTAssertEqual(
            ReaderLayoutPolicy.bottomMenuCompactHeight, 308)
    }
    func testAaPanelDefaultCompactDragExpand() {
        // 打开同睡眠 308，拖高临时展开至屏高 85%
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 0, viewHeight: 800), 308)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 100, viewHeight: 800), 300)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 9999, viewHeight: 800), 680)
    }
}
