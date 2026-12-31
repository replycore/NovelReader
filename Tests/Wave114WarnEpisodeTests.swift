import XCTest
@testable import NovelReader

final class Wave114WarnEpisodeTests: XCTestCase {
    func testRearmOnlyWhenNextCached() {
        XCTAssertTrue(NetworkFallbackPolicy
            .warnEpisodeRearmed(nextCached: true))
        XCTAssertFalse(NetworkFallbackPolicy
            .warnEpisodeRearmed(nextCached: false))
    }
    func testSlowEpisodeWarnsOnce() {
        // 日志形态：idx7 提醒，idx8 迟到成功在线，
        // idx9 仍未缓存——episode 未重新武装，不再提醒
        var active = true
        active = active && !NetworkFallbackPolicy
            .warnEpisodeRearmed(nextCached: false)
        XCTAssertTrue(active)
        // 补上缓存后重新武装，下一次慢合成可再提醒
        active = active && !NetworkFallbackPolicy
            .warnEpisodeRearmed(nextCached: true)
        XCTAssertFalse(active)
    }
}
