import XCTest
@testable import NovelReader

final class Wave87TransitionPauseConfigTests: XCTestCase {
    func testDefaultFollowsSentencePause() {
        var s = TTSSettings()
        XCTAssertNil(s.transitionPauseMs)
        XCTAssertEqual(s.effectiveTransitionPauseMs,
                       s.pauses.sentence)
        s.pauses.sentence = 400
        XCTAssertEqual(s.effectiveTransitionPauseMs, 400)
    }
    func testExplicitValueIndependentAndClamped() throws {
        var s = TTSSettings()
        s.transitionPauseMs = 800
        s.pauses.sentence = 100
        XCTAssertEqual(s.effectiveTransitionPauseMs, 800)
        s.transitionPauseMs = 9999
        XCTAssertEqual(s.effectiveTransitionPauseMs, 2000)
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(TTSSettings.self, from: data)
        XCTAssertEqual(back.transitionPauseMs, 2000)
    }
    func testOldJSONAndReset() throws {
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data("{}".utf8))
        XCTAssertNil(old.transitionPauseMs)
        var s = TTSSettings(); s.transitionPauseMs = 0
        XCTAssertEqual(s.effectiveTransitionPauseMs, 0)
        s.resetToDefaultsKeepingVoice()
        XCTAssertNil(s.transitionPauseMs)
    }
}
