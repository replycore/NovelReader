import XCTest
@testable import NovelReader

/// D-104：首页 WiFi 图标点按直开直关不打开页面，
/// 开启状态横条保留查看二维码/关闭。
final class Wave63WiFiIconToggleTests: XCTestCase {

    func testToggleAction() {
        XCTAssertEqual(WiFiTransferPolicy.toggleAction(
            isRunning: false, isStarting: false), .start)
        XCTAssertEqual(WiFiTransferPolicy.toggleAction(
            isRunning: true, isStarting: false), .stop)
        // 启动中点按取消，不重复 start
        XCTAssertEqual(WiFiTransferPolicy.toggleAction(
            isRunning: false, isStarting: true), .stop)
        XCTAssertEqual(WiFiTransferPolicy.toggleAction(
            isRunning: true, isStarting: true), .stop)
    }

    func testToolbarAccessibilityLabel() {
        XCTAssertEqual(
            WiFiTransferPolicy.toolbarAccessibilityLabel(
                isRunning: false, isStarting: false),
            "开启 WiFi 传书")
        XCTAssertEqual(
            WiFiTransferPolicy.toolbarAccessibilityLabel(
                isRunning: true, isStarting: false),
            "关闭 WiFi 传书")
        XCTAssertEqual(
            WiFiTransferPolicy.toolbarAccessibilityLabel(
                isRunning: false, isStarting: true),
            "关闭 WiFi 传书")
    }

    /// 横条口径不变：开启/启动中显示（查看二维码/
    /// 关闭），关闭后消失。
    func testStatusEntryUnchanged() {
        XCTAssertTrue(WiFiTransferPolicy.showsHomeEntry(
            isRunning: true, isStarting: false))
        XCTAssertTrue(WiFiTransferPolicy.showsHomeEntry(
            isRunning: false, isStarting: true))
        XCTAssertFalse(WiFiTransferPolicy.showsHomeEntry(
            isRunning: false, isStarting: false))
    }
}
