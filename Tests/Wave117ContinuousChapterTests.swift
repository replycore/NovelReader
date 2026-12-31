import XCTest
@testable import NovelReader

final class Wave117ContinuousChapterTests: XCTestCase {
    func testPausedRemotePlayResumes() {
        XCTAssertEqual(RemoteResumePolicy.action(
            isPaused: true, isIdle: false,
            hasRetainedBook: true), .resume)
    }

    func testChapterEndIdleRemotePlayContinues() {
        // D-159 日志形态：章末自然播完 state=idle、
        // 书/章身份保留，耳机 play 必须续下一章，
        // 不能被 resume 的 paused 守卫挡掉
        XCTAssertEqual(RemoteResumePolicy.action(
            isPaused: false, isIdle: true,
            hasRetainedBook: true), .continueNextChapter)
    }

    func testIdleWithoutBookIgnored() {
        // 手动停止清身份后耳机 play 不擅自起播
        XCTAssertEqual(RemoteResumePolicy.action(
            isPaused: false, isIdle: true,
            hasRetainedBook: false), .ignore)
    }

    func testPlayingRemotePlayIgnored() {
        XCTAssertEqual(RemoteResumePolicy.action(
            isPaused: false, isIdle: false,
            hasRetainedBook: true), .ignore)
    }
}
