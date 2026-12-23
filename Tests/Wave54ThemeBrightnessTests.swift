import XCTest
@testable import NovelReader

/// D-90：底栏翻页/主题入口、主题页字体/背景
/// 颜色选择器与各自亮度。
final class Wave54ThemeBrightnessTests: XCTestCase {

    func testHexScaledBrightness() {
        XCTAssertEqual(HexColor.scaled("#FF8040", brightness: 1),
                       "#FF8040")
        XCTAssertEqual(HexColor.scaled("#FF8040", brightness: 0.5),
                       "#804020")
        XCTAssertEqual(HexColor.scaled("#FF8040", brightness: 0),
                       "#000000")
        XCTAssertEqual(HexColor.scaled("bad", brightness: 0.5), "bad")
    }

    func testBrightnessDefaultsAndRoundTrip() throws {
        var s = ReaderSettings()
        XCTAssertEqual(s.textBrightness, 1)
        XCTAssertEqual(s.backgroundBrightness, 1)
        s.textBrightness = 0.6
        s.backgroundBrightness = 0.8
        s.useCustomColors = true
        s.customTextHex = "#40331F"
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(ReaderSettings.self,
                                            from: data)
        XCTAssertEqual(back.textBrightness, 0.6)
        XCTAssertEqual(back.backgroundBrightness, 0.8)
    }

    func testOldJSONDefaultsAndClamp() throws {
        let old = try JSONDecoder().decode(
            ReaderSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.textBrightness, 1)
        XCTAssertEqual(old.backgroundBrightness, 1)
        let wild = try JSONDecoder().decode(
            ReaderSettings.self,
            from: Data(#"{"textBrightness":0.01,"backgroundBrightness":9}"#.utf8))
        XCTAssertEqual(wild.textBrightness, 0.3)
        XCTAssertEqual(wild.backgroundBrightness, 1)
    }

    func testAaTabsIncludeTheme() {
        XCTAssertTrue(AaView.AaTab.allCases.contains(.theme))
        XCTAssertTrue(AaView.AaTab.allCases.contains(.page))
    }
}
