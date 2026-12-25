import XCTest
@testable import NovelReader

/// D-107：全屏听书下拉关闭。只跟向下纵向占优
/// 拖动，超阈值/快速下甩收起，其余回弹。
final class Wave66FullscreenSwipeDownTests: XCTestCase {
    func testOffsetFollowsDownwardDrag() {
        XCTAssertEqual(ListeningControlPolicy.swipeDownOffset(
            translationX: 10, translationY: 80), 80)
        XCTAssertEqual(ListeningControlPolicy.swipeDownOffset(
            translationX: 0, translationY: 1), 1)
    }
    func testOffsetIgnoresUpwardAndHorizontal() {
        XCTAssertEqual(ListeningControlPolicy.swipeDownOffset(
            translationX: 0, translationY: -60), 0)
        XCTAssertEqual(ListeningControlPolicy.swipeDownOffset(
            translationX: 90, translationY: 60), 0)
        XCTAssertEqual(ListeningControlPolicy.swipeDownOffset(
            translationX: -90, translationY: 60), 0)
    }
    func testDismissPastThreshold() {
        XCTAssertTrue(ListeningControlPolicy
            .swipeDownShouldDismiss(translationY: 121,
                                    predictedEndY: 121))
        XCTAssertFalse(ListeningControlPolicy
            .swipeDownShouldDismiss(translationY: 120,
                                    predictedEndY: 120))
    }
    func testDismissFastFlickAndRebound() {
        XCTAssertTrue(ListeningControlPolicy
            .swipeDownShouldDismiss(translationY: 50,
                                    predictedEndY: 320))
        XCTAssertFalse(ListeningControlPolicy
            .swipeDownShouldDismiss(translationY: 30,
                                    predictedEndY: 400))
        XCTAssertFalse(ListeningControlPolicy
            .swipeDownShouldDismiss(translationY: 80,
                                    predictedEndY: 200))
    }
}
