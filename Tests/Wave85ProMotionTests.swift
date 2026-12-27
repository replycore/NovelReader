import XCTest
@testable import NovelReader

final class Wave85ProMotionTests: XCTestCase {
    /// 全局动画 120Hz（D-126）：主 App Info.plist 必须声明
    /// CADisableMinimumFrameDurationOnPhone=true，解除 iPhone
    /// 上动画 60Hz 上限；TEST_HOST 下 Bundle.main 即主 App。
    func testProMotionUnlockDeclared() {
        let value = Bundle.main.infoDictionary?[
            "CADisableMinimumFrameDurationOnPhone"] as? Bool
        XCTAssertEqual(value, true)
    }
}
