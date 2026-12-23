import XCTest
@testable import NovelReader

/// D-94：首页左滑修正——全滑朗读不进书
/// （行内容去 NavigationLink 改程序化导航，
/// 视图层），一段露出按钮恢复可点朗读/暂停。
final class Wave57SwipeTapTests: XCTestCase {
    func testRowTapOpensOnlyWhenNotRevealed() {
        XCTAssertEqual(
            QuickListenPolicy.swipeRowTap(revealed: false),
            .open)
        XCTAssertEqual(
            QuickListenPolicy.swipeRowTap(revealed: true),
            .close)
    }

    func testRevealedButtonTapPlays() {
        XCTAssertEqual(
            QuickListenPolicy.swipeButtonTap(), .play)
    }

    func testStagesUnchanged() {
        // 一段松手只露出（等点按钮），二段松手朗读
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -72),
            .reveal)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -200),
            .play)
    }
}
