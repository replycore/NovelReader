import XCTest
@testable import NovelReader

/// D-106：阅读底栏三页半屏紧凑。睡眠定高、
/// 多音字按规则数定高封顶、Aa 默认加高不截行。
final class Wave65BottomSheetCompactTests: XCTestCase {
    func testSleepSheetFixedCompactHeight() {
        XCTAssertEqual(ReaderLayoutPolicy.sleepSheetHeight(), 308)
    }
    func testPronunciationSheetHeightByRuleCount() {
        XCTAssertEqual(ReaderLayoutPolicy
            .pronunciationSheetHeight(ruleCount: 0), 252)
        XCTAssertEqual(ReaderLayoutPolicy
            .pronunciationSheetHeight(ruleCount: 1), 252)
        XCTAssertEqual(ReaderLayoutPolicy
            .pronunciationSheetHeight(ruleCount: 3), 364)
        XCTAssertEqual(ReaderLayoutPolicy
            .pronunciationSheetHeight(ruleCount: 30), 520)
    }
    func testAaPanelDefaultTaller() {
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 0, viewHeight: 800), 496)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 100, viewHeight: 800), 300)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 9999, viewHeight: 800), 680)
    }
}
