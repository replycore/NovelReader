import XCTest
@testable import NovelReader

/// D-75：0.10.0(7) 真机崩溃回归——spine .min + 双面时
/// 非动画 setViewControllers 只能传正面 1 个 VC
final class Wave37CurlCrashFixTests: XCTestCase {
    func testNonAnimatedSetExcludesBack() {
        XCTAssertFalse(CurlSetPolicy.includesBack(animated: false))
    }
    func testAnimatedTurnIncludesBack() {
        XCTAssertTrue(CurlSetPolicy.includesBack(animated: true))
    }
}
