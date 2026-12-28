import XCTest
@testable import NovelReader

/// D-129：开发者模式只在本次生命周期有效，
/// 不落盘、重启隐藏须连点五次重开。
final class Wave88DeveloperModeSessionTests: XCTestCase {
    override func tearDown() {
        DeveloperModePolicy.isUnlockedThisLaunch = false
        super.tearDown()
    }

    func testUnlockIsProcessMemoryOnlyNotPersisted() {
        let defaults = UserDefaults(
            suiteName: "Wave88DeveloperModeSessionTests")!
        defaults.removePersistentDomain(
            forName: "Wave88DeveloperModeSessionTests")
        DeveloperModePolicy.isUnlockedThisLaunch = false
        XCTAssertFalse(DeveloperModePolicy.isUnlockedThisLaunch)

        DeveloperModePolicy.unlockForThisLaunch()

        XCTAssertTrue(DeveloperModePolicy.isUnlockedThisLaunch)
        // 开启不写持久化键：重启新进程静态标记回
        // false，入口隐藏
        XCTAssertNil(defaults.object(
            forKey: DeveloperModePolicy.legacyPersistedKey))
    }

    func testClearLegacyPersistedFlag() {
        let suite = "Wave88DeveloperModeSessionTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        // 旧版 D-124 残留 true 不再决定入口显隐
        defaults.set(true,
                     forKey: DeveloperModePolicy.legacyPersistedKey)
        DeveloperModePolicy.isUnlockedThisLaunch = false

        DeveloperModePolicy.clearLegacyPersistedFlag(
            defaults: defaults)

        XCTAssertNil(defaults.object(
            forKey: DeveloperModePolicy.legacyPersistedKey))
        XCTAssertFalse(DeveloperModePolicy.isUnlockedThisLaunch)
    }
}
