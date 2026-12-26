import XCTest
@testable import NovelReader

final class Wave81SimulateOutageTests: XCTestCase {
    func testSimulateBlocksOnlineSynthesisNotOffline() {
        XCTAssertTrue(NetworkFallbackPolicy.shouldBlockSynthesis(
            simulating: true, engineIsOffline: false))
        XCTAssertFalse(NetworkFallbackPolicy.shouldBlockSynthesis(
            simulating: true, engineIsOffline: true))
        XCTAssertFalse(NetworkFallbackPolicy.shouldBlockSynthesis(
            simulating: false, engineIsOffline: false))
    }

    func testKeepWindowFourSentences() {
        XCTAssertEqual(NetworkFallbackPolicy
            .simulatedKeepThroughIndex(currentIndex: 9), 12)
        XCTAssertNil(NetworkFallbackPolicy
            .simulatedKeepThroughIndex(currentIndex: -1))
    }

    func testDiscardLateSuccessBeyondKeepWindow() {
        // 断网前发出、保留窗口外的迟到成功丢弃记账
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldDiscardSimulatedSuccess(
                simulating: true, index: 13, currentIndex: 9))
        // 保留窗口内（含最后一句缓存）保留
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldDiscardSimulatedSuccess(
                simulating: true, index: 12, currentIndex: 9))
        // 未模拟不丢弃
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldDiscardSimulatedSuccess(
                simulating: false, index: 13, currentIndex: 9))
    }

    func testPromptVolumeDefaultBelowBodyAndPersisted() throws {
        // 默认 50 小于正文混音压低后的 60%
        XCTAssertEqual(TTSSettings().promptVolumePercent, 50)
        var settings = TTSSettings()
        settings.promptVolumePercent = 30
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(
            TTSSettings.self, from: data).promptVolumePercent, 30)
        // 旧 JSON 无字段取默认 50
        XCTAssertEqual(try JSONDecoder().decode(
            TTSSettings.self, from: Data("{}".utf8))
            .promptVolumePercent, 50)
        // 恢复默认回 50
        settings.resetToDefaultsKeepingVoice()
        XCTAssertEqual(settings.promptVolumePercent, 50)
    }

    func testIgnoreLateSimulatedFailureAfterRestore() {
        let message = NetworkFallbackPolicy.simulatedFailureMessage
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldIgnoreSimulatedFailure(
                simulating: false, message: message))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldIgnoreSimulatedFailure(
                simulating: true, message: message))
        // 真实失败文案不忽略
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldIgnoreSimulatedFailure(
                simulating: false, message: "Azure 网络失败：x"))
    }
}
