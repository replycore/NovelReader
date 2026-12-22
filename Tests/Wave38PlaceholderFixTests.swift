import XCTest
@testable import NovelReader

/// D-76：0.10.1(8) 真机黄底红禁止符号占位图回归。
/// 根因 drawingGroup 栅格化画不了 UIKit 承载视图
/// （卷页/选字/ScrollView），已移除（源码无 drawingGroup，
/// 由 CI 前静态检查保证）；此处锁面板紧凑高纯逻辑。
final class Wave38PlaceholderFixTests: XCTestCase {
    func testPanelHeightFollowsContent() {
        // 内容 260 < 封顶 340：按内容，不恒占空高
        XCTAssertEqual(
            ReaderLayoutPolicy.ballPanelHeight(
                contentHeight: 260, viewHeight: 900), 260)
    }
    func testPanelHeightCappedInLandscape() {
        // 横屏 350：封顶 = 350-16-52-8-8 = 266，内容超则封顶滚动
        XCTAssertEqual(
            ReaderLayoutPolicy.ballPanelHeight(
                contentHeight: 340, viewHeight: 350), 266)
    }
    func testPanelHeightUnmeasuredUsesCap() {
        XCTAssertEqual(
            ReaderLayoutPolicy.ballPanelHeight(
                contentHeight: 0, viewHeight: 900), 340)
    }
}
