import XCTest
@testable import NovelReader

final class Wave82TransitionGapTests: XCTestCase {
    func testTransitionGapFloorNormalSentencePause() {
        // 计划停顿 0、刚播完：补满正常句间 250
        XCTAssertEqual(NetworkFallbackPolicy
            .additionalTransitionWaitMs(
                normalSentencePauseMs: 250,
                elapsedSincePreviousEndMs: 0), 250)
        // 已等 100：只补差额 150
        XCTAssertEqual(NetworkFallbackPolicy
            .additionalTransitionWaitMs(
                normalSentencePauseMs: 250,
                elapsedSincePreviousEndMs: 100), 150)
    }

    func testTransitionGapNoStackingBeyondNormal() {
        // 段落档计划停顿 450 已超下限：不叠加
        XCTAssertEqual(NetworkFallbackPolicy
            .additionalTransitionWaitMs(
                normalSentencePauseMs: 250,
                elapsedSincePreviousEndMs: 450), 0)
        // 合成重试已耗 2 秒：不额外等
        XCTAssertEqual(NetworkFallbackPolicy
            .additionalTransitionWaitMs(
                normalSentencePauseMs: 250,
                elapsedSincePreviousEndMs: 2000), 0)
        // 用户句间停顿设 0：尊重设置不强加
        XCTAssertEqual(NetworkFallbackPolicy
            .additionalTransitionWaitMs(
                normalSentencePauseMs: 0,
                elapsedSincePreviousEndMs: 0), 0)
    }
}
