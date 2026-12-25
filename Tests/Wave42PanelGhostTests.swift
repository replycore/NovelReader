import XCTest
@testable import NovelReader

/// D-78：面板残影防回潮。根因半透明底+大阴影+
/// frame 高逐帧变化离屏合成拖尾；ReaderView 已无
/// shadow、面板底不透明（源码静态检查保证）。
/// 此处锁面板高纯逻辑不回归。
final class Wave42PanelGhostTests: XCTestCase {
    func testAaPanelHeightClamp() {
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 0, viewHeight: 800), 496)
        XCTAssertEqual(ReaderLayoutPolicy.aaPanelHeight(
            stored: 9999, viewHeight: 800), 680)
    }
}
