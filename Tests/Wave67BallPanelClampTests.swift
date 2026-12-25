import XCTest
@testable import NovelReader

/// D-108：悬浮球长按展开面板靠边缘超屏。面板独立
/// 夹回屏内四边留边距，球靠左/右/上/下都不超，
/// 首页书内同口径。
final class Wave67BallPanelClampTests: XCTestCase {
    private func shift(_ offset: CGSize,
                       viewWidth: CGFloat = 390,
                       viewHeight: CGFloat = 800,
                       panelWidth: CGFloat = 270,
                       panelHeight: CGFloat = 244,
                       bottomPadding: CGFloat = 110) -> CGSize {
        ReaderLayoutPolicy.ballPanelShift(
            totalOffset: offset, panelWidth: panelWidth,
            panelHeight: panelHeight, viewWidth: viewWidth,
            viewHeight: viewHeight, bottomPadding: bottomPadding)
    }

    func testLeftBottomNoShift() {
        XCTAssertEqual(shift(.zero), .zero)
    }

    func testRightSnapPanelClampedInside() {
        // 球贴右：偏移 390-56-32=302，面板左缘 318，
        // 夹回 104，右缘 374=屏宽-16
        let s = shift(CGSize(width: 302, height: 0))
        XCTAssertEqual(s.width, -214)
        XCTAssertEqual(s.height, 0)
        XCTAssertEqual(16 + 302 + s.width + 270, 390 - 16)
    }

    func testTopBallPanelFlipsBelowBall() {
        // 球拖到顶：偏移 -580，球顶 54，上方放不下
        // 244 高面板，翻到球下方（顶 116）不超上边
        let s = shift(CGSize(width: 0, height: -580))
        let panelTop = 800 - 110 - 56 - 6 - 244 - 580 + s.height
        XCTAssertEqual(panelTop, 116)
        XCTAssertGreaterThanOrEqual(panelTop, 8)
        XCTAssertLessThanOrEqual(panelTop + 244, 800 - 8)
    }

    func testNarrowScreenPanelWidthShrinks() {
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelWidth(
            viewWidth: 390), 270)
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelWidth(
            viewWidth: 280), 248)
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelWidth(
            viewWidth: 280, natural: 260), 248)
        // 窄屏球贴右面板仍夹回左缘 16
        let s = shift(CGSize(width: 192, height: 0),
                      viewWidth: 280, panelWidth: 248)
        XCTAssertEqual(16 + 192 + s.width, 16)
    }

    func testHomePanelNoShiftPortrait() {
        // 首页球左下、面板 260 宽：不偏移不超屏
        let s = shift(.zero, panelWidth: 260,
                      panelHeight: 160, bottomPadding: 28)
        XCTAssertEqual(s, .zero)
    }
}
