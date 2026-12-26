import XCTest
@testable import NovelReader

/// D-80：SwiftUI Text 忽略 NSParagraphStyle，正文改
/// UITextView 渲染与测高同引擎；悬浮面板高确定估算
/// 无测高反馈环。
final class Wave44RenderMeasureTests: XCTestCase {

    func testBallPanelEstimateDeterministic() {
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: true), 207)
        XCTAssertEqual(ReaderLayoutPolicy
            .ballPanelContentEstimate(hasFavorites: false), 212)
        // 竖屏按内容高
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelHeight(
            contentHeight: 244, viewHeight: 863), 244)
        // 横屏 350：可用高 266 > 内容 244，不封顶
        // （收紧后横屏也装得下，D-84）
        XCTAssertEqual(ReaderLayoutPolicy.ballPanelHeight(
            contentHeight: 244, viewHeight: 350), 244)
    }
}
