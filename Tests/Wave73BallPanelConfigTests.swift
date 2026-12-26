import XCTest
@testable import NovelReader

/// D-114：悬浮球长按振动；展开面板删定时区
/// （底栏睡眠/听书页仍在），加进入配置入口；
/// 面板估算随之变矮。
final class Wave73BallPanelConfigTests: XCTestCase {
    func testEstimateWithoutSleepSection() {
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: true), 207)
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: false), 212)
    }
    func testEstimateFitsLandscape() {
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelHeight(
            contentHeight: ReaderLayoutPolicy
                .ballPanelContentEstimate(hasFavorites: false),
            viewHeight: 350), 212)
    }
    func testSleepPresetsStillExistForSleepSheet() {
        XCTAssertEqual(SleepTimerPreset.minutes,
                       [15, 30, 45, 60])
        XCTAssertEqual(SleepTimerPreset.chapters,
                       [1, 2, 3, 5])
    }
}
