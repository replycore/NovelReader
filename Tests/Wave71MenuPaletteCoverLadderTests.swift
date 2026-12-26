import XCTest
@testable import NovelReader

/// D-112：底栏菜单 C 版渐变浮层配色派生（无白卡）+
/// 灵动岛封面压缩阶梯（超限降档保真封面）。
final class Wave71MenuPaletteCoverLadderTests: XCTestCase {
    func testLightPaletteGradientAndCardTintedNotWhite() {
        // 米黄主题底 #F5EDD9、字 #40331F
        let palette = ReaderMenuPalette(
            backgroundHex: "#F5EDD9", textHex: "#40331F",
            dark: false)
        XCTAssertFalse(palette.dark)
        // 渐变上浅下深，且都不是纯白
        let top = HexColor.parse(palette.gradientTopHex)!
        let bottom = HexColor.parse(palette.gradientBottomHex)!
        XCTAssertGreaterThan(top.r, bottom.r)
        XCTAssertNotEqual(palette.gradientTopHex, "#FFFFFF")
        XCTAssertNotEqual(palette.cardHex, "#FFFFFF")
        // 卡面比底浅但保留主题色调（蓝通道明显低于红）
        let card = HexColor.parse(palette.cardHex)!
        XCTAssertGreaterThan(card.r, 0.93)
        XCTAssertLessThan(card.b, card.r - 0.03)
        // 芯片比底深一档
        let chip = HexColor.parse(palette.chipHex)!
        XCTAssertLessThan(chip.r, top.r)
    }

    func testDarkPaletteStaysDark() {
        let palette = ReaderMenuPalette(
            backgroundHex: "#000000", textHex: "#BFBFBA",
            dark: true)
        XCTAssertTrue(palette.dark)
        for hex in [palette.gradientTopHex,
                    palette.gradientBottomHex,
                    palette.cardHex, palette.chipHex] {
            let rgb = HexColor.parse(hex)!
            XCTAssertLessThan(rgb.r, 0.25, hex)
        }
        // 渐变上浅下深
        XCTAssertGreaterThan(
            HexColor.parse(palette.gradientTopHex)!.r,
            HexColor.parse(palette.gradientBottomHex)!.r)
    }

    func testPaletteFromSettingsFollowsTheme() {
        var settings = ReaderSettings()
        settings.themeName = "米黄"
        XCTAssertFalse(ReaderMenuPalette(settings: settings).dark)
        settings.themeName = "纯黑"
        XCTAssertTrue(ReaderMenuPalette(settings: settings).dark)
    }

    func testBlendClampsAndRejectsBadHex() {
        XCTAssertEqual(HexColor.blend("#000000", "#FFFFFF",
                                      fraction: 0.5),
                       "#808080")
        XCTAssertEqual(HexColor.blend("#000000", "#FFFFFF",
                                      fraction: 2),
                       "#FFFFFF")
        XCTAssertEqual(HexColor.blend("bad", "#FFFFFF",
                                      fraction: 0.5),
                       "bad")
    }

    func testCoverLadderPicksFirstWithinLimit() {
        // 首档超限、次档进限：选次档保真封面
        XCTAssertEqual(
            ListeningCoverPolicy.pickLadder(
                sizes: [4200, 2600, 1800]), 1)
        XCTAssertEqual(
            ListeningCoverPolicy.pickLadder(sizes: [900]), 0)
        XCTAssertNil(
            ListeningCoverPolicy.pickLadder(
                sizes: [9000, 6000, nil, 3100]))
        XCTAssertNil(ListeningCoverPolicy.pickLadder(sizes: []))
        // 阶梯单调降质/缩小
        let ladder = ListeningCoverPolicy.ladder
        XCTAssertGreaterThan(ladder.count, 2)
        for i in 1..<ladder.count {
            XCTAssertLessThanOrEqual(ladder[i].width,
                                     ladder[i - 1].width)
        }
    }
}
