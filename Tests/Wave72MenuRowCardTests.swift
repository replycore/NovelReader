import XCTest
@testable import NovelReader

/// D-113：底栏菜单白卡残留修复——行背景须逐
/// Section/行挂（容器挂载不传播，真机实证）；
/// 本组锁行卡色本身：各主题卡面同色系非纯白，
/// 与渐变底可区分，深色主题卡面保持深色。
final class Wave72MenuRowCardTests: XCTestCase {
    func testAllThemeCardsTintedNotWhite() {
        for theme in ReaderTheme.all {
            var settings = ReaderSettings()
            settings.themeName = theme.name
            let palette = ReaderMenuPalette(settings: settings)
            XCTAssertNotEqual(palette.cardHex, "#FFFFFF",
                              theme.name)
            // 卡面与渐变下端不同色，行卡轮廓可辨
            XCTAssertNotEqual(palette.cardHex,
                              palette.gradientBottomHex,
                              theme.name)
        }
    }

    func testScreenshotThemeCardKeepsWarmTint() {
        // 真机截图米黄主题：卡面暖色调（红>蓝），
        // 不是系统白卡
        let palette = ReaderMenuPalette(
            backgroundHex: "#F5EDD9", textHex: "#40331F",
            dark: false)
        let card = HexColor.parse(palette.cardHex)!
        XCTAssertGreaterThan(card.r, card.b + 0.03)
        XCTAssertLessThan(card.b, 0.97)
    }

    func testDarkThemeCardStaysDark() {
        var settings = ReaderSettings()
        settings.themeName = "纯黑"
        let palette = ReaderMenuPalette(settings: settings)
        let card = HexColor.parse(palette.cardHex)!
        XCTAssertLessThan(card.r, 0.2)
        XCTAssertLessThan(card.g, 0.2)
        XCTAssertLessThan(card.b, 0.2)
    }
}
