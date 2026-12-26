import XCTest
@testable import NovelReader

/// D-115：底栏四菜单高度统一按睡眠 308，
/// 可临时上拉展开显示更多。
final class Wave74BottomMenuHeightTests: XCTestCase {
    func testCompactHeightIsSleepHeight() {
        XCTAssertEqual(
            ReaderLayoutPolicy.bottomMenuCompactHeight, 308)
    }
    func testAaOpensCompactRegardlessOfScreen() {
        for height: CGFloat in [700, 800, 932] {
            XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
                stored: 0, viewHeight: height), 308)
        }
    }
    func testAaDragUpExpandsBeyondCompact() {
        XCTAssertGreaterThan(ReaderLayoutPolicy.aaPanelHeight(
            stored: 600, viewHeight: 800),
            ReaderLayoutPolicy.bottomMenuCompactHeight)
        // 横屏矮屏紧凑高夹回屏内可用高
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 0, viewHeight: 350), 300)
    }
}
