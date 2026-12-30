import XCTest
@testable import NovelReader

/// D-147：听书页音色列表可手动折叠——多音色
/// 默认折叠只显当前，展开选/收藏，少音色默认展开
final class Wave106VoiceListCollapseTests: XCTestCase {

    func testManyVoicesCollapsedByDefault() {
        // 截图形态：Read Aloud 14 个音色平铺占屏
        XCTAssertFalse(VoiceListCollapsePolicy
            .defaultExpanded(count: 14))
        XCTAssertFalse(VoiceListCollapsePolicy
            .isExpanded(manual: nil, count: 14))
    }

    func testFewVoicesExpandedByDefault() {
        XCTAssertTrue(VoiceListCollapsePolicy
            .defaultExpanded(count: 1))
        XCTAssertTrue(VoiceListCollapsePolicy
            .defaultExpanded(
                count: VoiceListCollapsePolicy
                    .autoExpandThreshold))
        XCTAssertFalse(VoiceListCollapsePolicy
            .defaultExpanded(
                count: VoiceListCollapsePolicy
                    .autoExpandThreshold + 1))
    }

    func testManualToggleOverridesDefault() {
        // 手动展开多音色列表 / 手动折叠少音色列表，
        // 本次页面生命周期以手动为准
        XCTAssertTrue(VoiceListCollapsePolicy
            .isExpanded(manual: true, count: 14))
        XCTAssertFalse(VoiceListCollapsePolicy
            .isExpanded(manual: false, count: 2))
    }

    func testSummaryShowsCurrentVoice() {
        XCTAssertEqual(
            VoiceListCollapsePolicy.summary(
                currentDisplay: "zh-CN-YunxiNeural",
                count: 14),
            "zh-CN-YunxiNeural · 14 个")
        // 未选/空当前音色不编造，只显总数
        XCTAssertEqual(
            VoiceListCollapsePolicy.summary(
                currentDisplay: nil, count: 14),
            "14 个音色")
        XCTAssertEqual(
            VoiceListCollapsePolicy.summary(
                currentDisplay: "  ", count: 0),
            "0 个音色")
    }
}
