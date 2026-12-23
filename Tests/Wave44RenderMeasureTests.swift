import XCTest
@testable import NovelReader

/// D-80：SwiftUI Text 忽略 NSParagraphStyle，正文改
/// UITextView 渲染与测高同引擎；悬浮面板高确定估算
/// 无测高反馈环。
final class Wave44RenderMeasureTests: XCTestCase {

    func testBallPanelEstimateDeterministic() {
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: true), 298)
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: false), 306)
        // 竖屏不封顶、横屏封顶滚动
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelHeight(
            contentHeight: 298, viewHeight: 863), 298)
        // 横屏 350：可用高 350-16-52-8-8=266 封顶滚动
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelHeight(
            contentHeight: 298, viewHeight: 350), 266)
    }
}
