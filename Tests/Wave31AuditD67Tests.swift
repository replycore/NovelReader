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
        // 竖屏拖到左上后转横屏：偏移夹回横屏范围内
        let clamped = ReaderLayoutPolicy.clampedBallOffset(
            CGSize(width: -306, height: -580),
            viewWidth: 800, viewHeight: 350)
        XCTAssertEqual(clamped.width, -306) // 横屏更宽，左偏合法
        XCTAssertEqual(clamped.height, -130)
        // 转回竖屏：左偏超界夹回
        let back = ReaderLayoutPolicy.clampedBallOffset(
            CGSize(width: -716, height: -130),
            viewWidth: 390, viewHeight: 800)
        XCTAssertEqual(back.width, -306)
        XCTAssertEqual(back.height, -130)
        // 正偏移（默认位右下之外）一律归零
        XCTAssertEqual(ReaderLayoutPolicy.clampedBallOffset(
            CGSize(width: 50, height: 50),
            viewWidth: 390, viewHeight: 800), .zero)
    }
}
