import XCTest
@testable import NovelReader

final class Wave110ResumeForceRetryTests: XCTestCase {
    func testManualResumeForcesOnlineRetryWhileDegraded() {
        // 降级中手动恢复播放：强制重试在线，
        // 不等失败退避到期（后段最长 300 秒）
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnResume(
                isDegraded: true, engineIsOffline: false,
                isPreview: false,
                fromInterruptionResume: false))
        // 中断自动恢复不是手动信号，不强制
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnResume(
                isDegraded: true, engineIsOffline: false,
                isPreview: false,
                fromInterruptionResume: true))
        // 未降级/离线引擎/试听无在线可重试
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnResume(
                isDegraded: false, engineIsOffline: false,
                isPreview: false,
                fromInterruptionResume: false))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnResume(
                isDegraded: true, engineIsOffline: true,
                isPreview: false,
                fromInterruptionResume: false))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnResume(
                isDegraded: true, engineIsOffline: false,
                isPreview: true,
                fromInterruptionResume: false))
    }

    func testForcedRetryOnlyCurrentAndLaterRetryable() {
        // 当前句起的网络类失败立即摘记账重排，
        // 已播过句不重排；配置类失败不在集合内
        // （调用方只传网络类集合），不被放行
        XCTAssertEqual(NetworkFallbackPolicy
            .forcedRetryIndices(
                retryableFailedIndices: [3, 5, 6, 9],
                currentIndex: 5),
            [5, 6, 9])
        XCTAssertEqual(NetworkFallbackPolicy
            .forcedRetryIndices(
                retryableFailedIndices: [],
                currentIndex: 5),
            [])
    }

    func testFallbackProbePausesWhilePaused() {
        // 暂停时探活停摆不锤请求（与 D-149 重置
        // 守望同口径），恢复播放强制重试补上
        XCTAssertFalse(NetworkFallbackPolicy
            .fallbackProbeShouldWork(stateIsPaused: true))
        XCTAssertTrue(NetworkFallbackPolicy
            .fallbackProbeShouldWork(stateIsPaused: false))
    }

    func testManualCachedSentencePlaysDiskWhileDegraded() {
        // 降级中手动指定句已落盘缓存：播缓存音频
        // 不读本地；连续朗读后续缓存句不放行，
        // 仍走探活宣布恢复，不来回跳音色
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldUseCachedAudioWhileDegraded(
                isDegraded: true, isCached: true,
                isManualTarget: true))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldUseCachedAudioWhileDegraded(
                isDegraded: true, isCached: true,
                isManualTarget: false))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldUseCachedAudioWhileDegraded(
                isDegraded: true, isCached: false,
                isManualTarget: true))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldUseCachedAudioWhileDegraded(
                isDegraded: false, isCached: true,
                isManualTarget: true))
    }
}
