import XCTest
@testable import NovelReader

final class Wave115FallbackTapRetryTests: XCTestCase {
    func testTapForcesOnlineRetryWhileDegraded() {
        // 降级状态文案点按：同手动恢复口径
        // 立即强制重试，不等退避/探活轮询
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnTap(
                isDegraded: true, engineIsOffline: false,
                isPreview: false))
        // 未降级/离线引擎/试听无在线可重试
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnTap(
                isDegraded: false, engineIsOffline: false,
                isPreview: false))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnTap(
                isDegraded: true, engineIsOffline: true,
                isPreview: false))
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldForceOnlineRetryOnTap(
                isDegraded: true, engineIsOffline: false,
                isPreview: true))
    }

    func testFallbackStatusTextAffordsTap() {
        // 各处状态文案同口径且明示可点重试
        XCTAssertTrue(NetworkFallbackPolicy
            .fallbackStatusText.contains("本地语音"))
        XCTAssertTrue(NetworkFallbackPolicy
            .fallbackStatusText.contains("立即重试"))
    }

    func testBallPanelEstimateGrowsForFallbackLine() {
        // 书内悬浮球面板降级多一行状态，
        // 高度估算同步加高不裁切
        XCTAssertEqual(
            ReaderLayoutPolicy.ballPanelContentEstimate(
                hasFavorites: false,
                isFallbackOffline: true)
            - ReaderLayoutPolicy.ballPanelContentEstimate(
                hasFavorites: false), 20)
    }
}
