import XCTest
@testable import NovelReader

/// D-101：浅色悬浮球/全屏听书跟随主题；
/// WiFi 传书常驻首页状态入口口径。
final class Wave61LightPaletteWiFiResidentTests: XCTestCase {

    func testReaderDarkByBuiltinTheme() {
        var settings = ReaderSettings()
        settings.themeName = "米黄"
        XCTAssertFalse(ListeningPalette.readerDark(
            settings: settings))
        settings.themeName = "纸白"
        XCTAssertFalse(ListeningPalette.readerDark(
            settings: settings))
        settings.themeName = "深灰"
        XCTAssertTrue(ListeningPalette.readerDark(
            settings: settings))
        settings.themeName = "纯黑"
        XCTAssertTrue(ListeningPalette.readerDark(
            settings: settings))
    }

    func testReaderDarkByCustomBackground() {
        var settings = ReaderSettings()
        settings.themeName = "米黄"
        settings.useCustomColors = true
        settings.customBackgroundHex = "#101418"
        XCTAssertTrue(ListeningPalette.readerDark(
            settings: settings))
        settings.customBackgroundHex = "#F5EED8"
        XCTAssertFalse(ListeningPalette.readerDark(
            settings: settings))
        // 背景亮度压暗后按实际亮度判深
        settings.backgroundBrightness = 0.3
        XCTAssertTrue(ListeningPalette.readerDark(
            settings: settings))
    }

    func testPaletteLightDarkDistinct() {
        let light = ListeningPalette(dark: false)
        let dark = ListeningPalette(dark: true)
        XCTAssertNotEqual(light.controlBackground,
                          dark.controlBackground)
        XCTAssertNotEqual(light.pageBackground,
                          dark.pageBackground)
        XCTAssertNotEqual(light.primaryText, dark.primaryText)
        XCTAssertNotEqual(light.unreadText, dark.unreadText)
    }

    func testWiFiHomeEntryVisibility() {
        XCTAssertTrue(WiFiTransferPolicy.showsHomeEntry(
            isRunning: true, isStarting: false))
        XCTAssertTrue(WiFiTransferPolicy.showsHomeEntry(
            isRunning: false, isStarting: true))
        XCTAssertFalse(WiFiTransferPolicy.showsHomeEntry(
            isRunning: false, isStarting: false))
    }

    func testWiFiStatusText() {
        XCTAssertEqual(
            WiFiTransferPolicy.statusText(
                isRunning: true, isStarting: false,
                address: "http://192.168.1.2:8080"),
            "WiFi 传书已开启 · http://192.168.1.2:8080")
        XCTAssertEqual(
            WiFiTransferPolicy.statusText(
                isRunning: true, isStarting: false,
                address: nil),
            "WiFi 传书已开启（取不到局域网地址）")
        XCTAssertEqual(
            WiFiTransferPolicy.statusText(
                isRunning: false, isStarting: true,
                address: nil),
            "WiFi 传书启动中…")
        XCTAssertEqual(
            WiFiTransferPolicy.statusText(
                isRunning: false, isStarting: false,
                address: nil),
            "WiFi 传书未开启")
    }
}
