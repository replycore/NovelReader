import XCTest
@testable import NovelReader

/// D-105：全屏听书底行五钮半屏紧凑定高，
/// 不用 .medium 留半屏空白。
final class Wave64CompactControlSheetTests: XCTestCase {

    func testSliderSheetsCompact() {
        for kind in ["rate", "pitch", "volume"] {
            XCTAssertEqual(ListeningControlPolicy
                .controlSheetHeight(kind: kind, favoriteCount: 0),
                196)
        }
    }

    func testSleepSheetHeight() {
        XCTAssertEqual(ListeningControlPolicy
            .controlSheetHeight(kind: "sleep", favoriteCount: 0),
            232)
    }

    func testVoiceSheetScalesAndCaps() {
        XCTAssertEqual(ListeningControlPolicy
            .controlSheetHeight(kind: "voice", favoriteCount: 0),
            168)
        XCTAssertEqual(ListeningControlPolicy
            .controlSheetHeight(kind: "voice", favoriteCount: 3),
            192)
        XCTAssertEqual(ListeningControlPolicy
            .controlSheetHeight(kind: "voice", favoriteCount: 30),
            340)
    }
}
