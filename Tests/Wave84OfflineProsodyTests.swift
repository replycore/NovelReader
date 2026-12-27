import XCTest
@testable import NovelReader

final class Wave84OfflineProsodyTests: XCTestCase {
    func testOfflineGroupIndependentFromOnline() {
        var s = TTSSettings()
        s.rate = 20; s.pitch = 10; s.volume = 30
        s.offlineRate = -10; s.offlinePitch = -5; s.offlineVolume = -20
        XCTAssertEqual(s.effectiveRate(fallbackOffline: false), 20)
        XCTAssertEqual(s.effectiveRate(fallbackOffline: true), -10)
        XCTAssertEqual(s.effectivePitch(fallbackOffline: true), -5)
        XCTAssertEqual(s.effectiveVolume(fallbackOffline: true), -20)
        s.setEffectiveRate(40, fallbackOffline: true)
        XCTAssertEqual(s.offlineRate, 40)
        XCTAssertEqual(s.rate, 20)
        s.setEffectiveRate(50, fallbackOffline: false)
        XCTAssertEqual(s.rate, 50)
        XCTAssertEqual(s.offlineRate, 40)
    }

    func testOfflineEngineUsesOfflineGroup() {
        var s = TTSSettings()
        s.engine = .offline
        s.rate = 20; s.offlineRate = -10
        XCTAssertEqual(s.effectiveRate(fallbackOffline: false), -10)
    }

    func testOldJSONInheritsOnlineValues() throws {
        let json = #"{"rate":25,"pitch":5,"volume":15}"#
        let s = try JSONDecoder().decode(
            TTSSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.offlineRate, 25)
        XCTAssertEqual(s.offlinePitch, 5)
        XCTAssertEqual(s.offlineVolume, 15)
    }

    func testRoundtripAndReset() throws {
        var s = TTSSettings()
        s.offlineRate = 33; s.offlinePitch = -7; s.offlineVolume = 44
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(TTSSettings.self, from: data)
        XCTAssertEqual(back.offlineRate, 33)
        XCTAssertEqual(back.offlinePitch, -7)
        XCTAssertEqual(back.offlineVolume, 44)
        s.resetToDefaultsKeepingVoice()
        XCTAssertEqual(s.offlineRate, 0)
        XCTAssertEqual(s.offlinePitch, 0)
        XCTAssertEqual(s.offlineVolume, 0)
    }
}
