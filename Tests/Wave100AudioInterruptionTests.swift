import XCTest
@testable import NovelReader

final class Wave100AudioInterruptionTests: XCTestCase {
    /// Siri 通知播报：短中断、ended 不带 shouldResume，
    /// 中断前在播 → 自动恢复（旧实现只认提示会一直停）
    func testShortInterruptionWithoutHintResumes() {
        XCTAssertTrue(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: false,
            interruptionDuration: 20,
            otherAudioPlaying: false))
        // 边界：恰 180 秒仍恢复，超过不抢播
        XCTAssertTrue(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: false,
            interruptionDuration: 180,
            otherAudioPlaying: false))
        XCTAssertFalse(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: false,
            interruptionDuration: 181,
            otherAudioPlaying: false))
    }

    /// 带 shouldResume：长中断（来电接听）也恢复
    func testHintResumesRegardlessOfDuration() {
        XCTAssertTrue(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: true,
            interruptionDuration: 3600,
            otherAudioPlaying: false))
    }

    /// 中断前已暂停 / 中断期间手动暂停：永不擅自续播
    func testUserPauseNeverAutoResumes() {
        XCTAssertFalse(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: false,
            userPausedDuringInterruption: false,
            shouldResumeHint: true,
            interruptionDuration: 5,
            otherAudioPlaying: false))
        XCTAssertFalse(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: true,
            shouldResumeHint: true,
            interruptionDuration: 5,
            otherAudioPlaying: false))
        XCTAssertFalse(AudioInterruptionPolicy.shouldDeferResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: true,
            shouldResumeHint: true,
            interruptionDuration: 5,
            otherAudioPlaying: true))
    }

    /// 其它音频仍在播：不立即抢播，挂起延迟恢复；
    /// 长中断无提示则连延迟也不挂
    func testOtherAudioDefersResume() {
        XCTAssertFalse(AudioInterruptionPolicy.shouldAutoResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: false,
            interruptionDuration: 20,
            otherAudioPlaying: true))
        XCTAssertTrue(AudioInterruptionPolicy.shouldDeferResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: false,
            interruptionDuration: 20,
            otherAudioPlaying: true))
        XCTAssertFalse(AudioInterruptionPolicy.shouldDeferResume(
            wasPlayingBeforeInterruption: true,
            userPausedDuringInterruption: false,
            shouldResumeHint: false,
            interruptionDuration: 3600,
            otherAudioPlaying: true))
        // 恢复重试间隔有限且递增，不无限锤会话激活
        XCTAssertEqual(
            AudioInterruptionPolicy.resumeRetryDelaysSeconds,
            [0, 0.6, 1.5, 3, 6])
    }
}
