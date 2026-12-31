import XCTest
@testable import NovelReader

final class Wave113SiriMixResumeTests: XCTestCase {
    /// 嵌套 began 保留首次记账：第二次 began 时
    /// state 已暂停，不得覆盖 wasPlaying（D-154）
    func testNestedBeganKeepsFirstAccounting() {
        let nested = AudioInterruptionPolicy.mergeBegan(
            hasActiveAccounting: true,
            existingWasPlaying: true,
            existingUserPaused: false,
            currentStateIsPlaying: false)
        XCTAssertTrue(nested.wasPlaying)
        XCTAssertFalse(nested.userPaused)
        XCTAssertTrue(nested.keepExistingStart)
        // 首次 began 用当前状态
        let first = AudioInterruptionPolicy.mergeBegan(
            hasActiveAccounting: false,
            existingWasPlaying: false,
            existingUserPaused: true,
            currentStateIsPlaying: true)
        XCTAssertTrue(first.wasPlaying)
        XCTAssertFalse(first.userPaused)
        XCTAssertFalse(first.keepExistingStart)
        // 中断前已暂停的首次 began 不擅自恢复
        let paused = AudioInterruptionPolicy.mergeBegan(
            hasActiveAccounting: false,
            existingWasPlaying: true,
            existingUserPaused: false,
            currentStateIsPlaying: false)
        XCTAssertFalse(paused.wasPlaying)
    }

    /// 远程暂停（Siri 播报/入耳检测）不取消
    /// 自动恢复；应用内手动暂停才取消
    func testRemotePauseKeepsAutoResume() {
        XCTAssertFalse(AudioInterruptionPolicy
            .pauseCancelsAutoResume(fromRemoteCommand: true))
        XCTAssertTrue(AudioInterruptionPolicy
            .pauseCancelsAutoResume(fromRemoteCommand: false))
    }

    /// 延迟恢复看门狗：提示消失恢复、未消失等待、
    /// 超时放弃不抢播
    func testDeferredWatchdogDecision() {
        XCTAssertEqual(AudioInterruptionPolicy
            .deferredResumeDecision(
                otherAudioPlaying: false,
                deferredElapsedSeconds: 4), .resumeNow)
        XCTAssertEqual(AudioInterruptionPolicy
            .deferredResumeDecision(
                otherAudioPlaying: true,
                deferredElapsedSeconds: 4), .keepWaiting)
        XCTAssertEqual(AudioInterruptionPolicy
            .deferredResumeDecision(
                otherAudioPlaying: true,
                deferredElapsedSeconds: 120), .giveUp)
    }

    /// 通知混音会话选项优先于独占；关时独占口径
    /// 不变。混音降音量 1/4、恢复回原口径
    func testNotificationMixOptionsAndDuck() {
        let mix = AudioInterruptionPolicy.sessionOptions(
            exclusiveAudio: true, notificationMix: true)
        XCTAssertTrue(mix.mixWithOthers)
        XCTAssertTrue(mix.duckOthers)
        let exclusive = AudioInterruptionPolicy
            .sessionOptions(exclusiveAudio: true,
                            notificationMix: false)
        XCTAssertFalse(exclusive.mixWithOthers)
        XCTAssertFalse(exclusive.duckOthers)
        let shared = AudioInterruptionPolicy
            .sessionOptions(exclusiveAudio: false,
                            notificationMix: false)
        XCTAssertTrue(shared.mixWithOthers)
        XCTAssertFalse(shared.duckOthers)
        XCTAssertEqual(AudioInterruptionPolicy.outputVolume(
            baseVolume: 1, mixDucked: true), 0.25)
        XCTAssertEqual(AudioInterruptionPolicy.outputVolume(
            baseVolume: 0.8, mixDucked: false), 0.8)
    }

    /// 设置字段：默认关、旧 JSON 缺字段回默认、
    /// 开后往返保留、恢复默认重置
    func testNotificationMixSettingCoding() throws {
        XCTAssertFalse(TTSSettings().notificationMixPlayback)
        var s = TTSSettings()
        s.notificationMixPlayback = true
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(
            TTSSettings.self, from: data)
        XCTAssertTrue(back.notificationMixPlayback)
        var reset = back
        reset.resetToDefaultsKeepingVoice()
        XCTAssertFalse(reset.notificationMixPlayback)
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(old.notificationMixPlayback)
    }
}
