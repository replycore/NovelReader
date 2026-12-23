import XCTest
@testable import NovelReader

/// D-91：首页列表左滑两段——第一段只露指示钮
/// 不朗读，全滑第二段松手才开始；首页起播不
/// 弹全屏（视图层移除，纯逻辑在此锁判定）。
final class Wave55SwipeListenTests: XCTestCase {
    func testFirstStageOnlyReveals() {
        // 小位移回弹关闭
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: 0), .close)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -20), .close)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(
                offset: -QuickListenPolicy.swipeRevealThreshold),
            .close)
        // 第一段：露出指示钮，不朗读
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -72), .reveal)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -179), .reveal)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(
                offset: -QuickListenPolicy.swipeFullThreshold),
            .reveal)
    }

    func testFullSwipePlays() {
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -181), .play)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: -240), .play)
        // 从露出态再滑第二段：-72 再滑过 108 才全滑
        let revealed = -QuickListenPolicy.swipeRevealWidth
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: revealed - 100),
            .reveal)
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: revealed - 120),
            .play)
    }

    func testRightSwipeNeverPlays() {
        XCTAssertEqual(
            QuickListenPolicy.swipeOutcome(offset: 50), .close)
    }
}
