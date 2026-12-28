import XCTest
@testable import NovelReader

/// D-134 设置说明收进 ⓘ：目录文案齐全无空，
/// 动态说明（后台播放开/关）两态都有文案
final class Wave93SettingsInfoButtonTests: XCTestCase {
    func testAllStaticInfoTextsPresent() {
        XCTAssertEqual(SettingsInfoText.allStatic.count, 8)
        for text in SettingsInfoText.allStatic {
            XCTAssertFalse(text.trimmingCharacters(
                in: .whitespaces).isEmpty)
        }
    }

    func testBackgroundPlaybackBothStates() {
        XCTAssertTrue(SettingsInfoText
            .backgroundPlayback(enabled: true).hasPrefix("开"))
        XCTAssertTrue(SettingsInfoText
            .backgroundPlayback(enabled: false).hasPrefix("关"))
    }
}
