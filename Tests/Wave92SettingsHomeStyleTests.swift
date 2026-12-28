import XCTest
@testable import NovelReader

/// D-133 设置页与首页同风格：共用 HomeStyle 数值锁定，
/// 防两页配色/圆角/间距漂移
final class Wave92SettingsHomeStyleTests: XCTestCase {
    func testHomeStylePaletteLocked() {
        XCTAssertEqual(HomeStyle.pageRGB(dark: false).red, 0.97)
        XCTAssertEqual(HomeStyle.pageRGB(dark: false).green, 0.95)
        XCTAssertEqual(HomeStyle.pageRGB(dark: false).blue, 0.91)
        XCTAssertEqual(HomeStyle.pageRGB(dark: true).red, 0.07)
        XCTAssertEqual(HomeStyle.accentRGB(dark: false).green, 0.42)
        XCTAssertEqual(HomeStyle.accentRGB(dark: true).green, 0.75)
        XCTAssertEqual(HomeStyle.cardWhiteOpacity(dark: false), 0.75)
        XCTAssertEqual(HomeStyle.cardWhiteOpacity(dark: true), 0.08)
    }

    func testHomeStyleGeometryMatchesHome() {
        XCTAssertEqual(HomeStyle.cardCornerRadius, 14)
        XCTAssertEqual(HomeStyle.pageHorizontalPadding, 16)
        XCTAssertEqual(HomeStyle.sectionSpacing, 12)
    }
}
