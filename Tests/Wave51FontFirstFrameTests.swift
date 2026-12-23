import XCTest
@testable import NovelReader

/// D-87：首次打开书籍字体闪变——启动预激活引用面
/// 收集与首帧门控判定。
final class Wave51FontFirstFrameTests: XCTestCase {

    func testReferencedNamesDedupAndSkipHeiAndCustom() {
        var kai = ReaderSettings()
        kai.font = .kai
        var kaiBold = ReaderSettings()
        kaiBold.font = .kai
        kaiBold.fontWeight = .bold
        var hei = ReaderSettings()
        hei.font = .hei
        var custom = ReaderSettings()
        custom.font = .song
        custom.customFontName = "MyFont"
        let names = FontFirstFramePolicy.referencedDownloadNames(
            settingsList: [kai, kai, kaiBold, hei, custom])
        XCTAssertEqual(names, ["STKaiti-SC-Regular", "STKaiti-SC-Black"])
    }

    func testGateOnlyWhilePendingNotTerminal() {
        XCTAssertTrue(FontFirstFramePolicy.shouldGate(
            hasPendingFont: true, isFailedOrTimedOut: false))
        XCTAssertFalse(FontFirstFramePolicy.shouldGate(
            hasPendingFont: true, isFailedOrTimedOut: true))
        XCTAssertFalse(FontFirstFramePolicy.shouldGate(
            hasPendingFont: false, isFailedOrTimedOut: false))
    }
}
