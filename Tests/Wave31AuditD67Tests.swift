import XCTest
@testable import NovelReader

/// D-67 审计 D-65/D-66：悬浮球横屏展开不顶出屏、
/// 旋转后偏移夹回屏内（其余为布局层修复靠真机清单：
/// Aa 打开球让位/缓存条不压页眉/图片页滑动换章）
final class Wave31AuditD67Tests: XCTestCase {

    func testBallBottomPaddingLandscapeExpanded() {
        // 竖屏展开保持默认底距；未展开任何屏高都默认
        XCTAssertEqual(ReaderLayoutPolicy.ballBottomPadding(
            viewHeight: 800, expanded: true), 110)
        XCTAssertEqual(ReaderLayoutPolicy.ballBottomPadding(
            viewHeight: 350, expanded: false), 110)
        // 横屏约 350 高展开：面板有效高度按屏高封顶（自然高
        // 340 本身+球就超屏），面板+球+底距不超屏高，
        // 关闭钮留在屏内可达；竖屏面板保持自然高
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelMaxHeight(
            viewHeight: 800), ReaderLayoutPolicy.ballPanelHeight)
        XCTAssertLessThan(ReaderLayoutPolicy.ballPanelMaxHeight(
            viewHeight: 350), ReaderLayoutPolicy.ballPanelHeight)
        let pad = ReaderLayoutPolicy.ballBottomPadding(
            viewHeight: 350, expanded: true)
        XCTAssertLessThan(pad, 110)
        XCTAssertLessThanOrEqual(
            pad + ReaderLayoutPolicy.ballDiameter + 8
                + ReaderLayoutPolicy.ballPanelMaxHeight(
                    viewHeight: 350), 350)
        // 极矮屏底距不为负
        XCTAssertEqual(ReaderLayoutPolicy.ballBottomPadding(
            viewHeight: 200, expanded: true), 16)
    }

    func testClampedBallOffsetAfterRotation() {
        // D-100 封面球默认左下，横向偏移正向右：
        // 横屏拖到右上后转竖屏，偏移夹回竖屏范围
        let clamped = ReaderLayoutPolicy.clampedBallOffset(
            CGSize(width: 716, height: -580),
            viewWidth: 800, viewHeight: 350)
        XCTAssertEqual(clamped.width, 712)
        XCTAssertEqual(clamped.height, -130)
        let back = ReaderLayoutPolicy.clampedBallOffset(
            CGSize(width: 712, height: -130),
            viewWidth: 390, viewHeight: 800)
        XCTAssertEqual(back.width, 302)
        XCTAssertEqual(back.height, -130)
        // 负横偏/正纵偏（默认位之外）一律归零
        XCTAssertEqual(ReaderLayoutPolicy.clampedBallOffset(
            CGSize(width: -50, height: 50),
            viewWidth: 390, viewHeight: 800), .zero)
    }
}
