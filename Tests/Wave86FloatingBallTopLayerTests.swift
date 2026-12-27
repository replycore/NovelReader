import XCTest
@testable import NovelReader

final class Wave86FloatingBallTopLayerTests: XCTestCase {
    /// 悬浮球全局最上层（D-127）：层级高于菜单栏/亮度
    /// 遮罩/Aa 面板/选字工具条，书内首页共用同一常量。
    func testFloatingBallIsTopLayer() {
        XCTAssertGreaterThan(
            ReaderLayoutPolicy.floatingBallZIndex,
            ReaderLayoutPolicy.selectionToolbarZIndex)
        XCTAssertGreaterThan(
            ReaderLayoutPolicy.selectionToolbarZIndex,
            ReaderLayoutPolicy.aaPanelZIndex)
        XCTAssertGreaterThan(
            ReaderLayoutPolicy.aaPanelZIndex,
            ReaderLayoutPolicy.brightnessZIndex)
        XCTAssertGreaterThan(
            ReaderLayoutPolicy.brightnessZIndex,
            ReaderLayoutPolicy.menuBarsZIndex)
    }
}
