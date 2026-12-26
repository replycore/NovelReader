import XCTest
@testable import NovelReader

/// D-116：底栏菜单点窗口外露出正文只收起，
/// 该次点击不翻页、不触发正文。
final class Wave75MenuOutsideTapTests: XCTestCase {
    func testOutsideTapDismissesOnlyWhenMenuOpen() {
        XCTAssertEqual(
            ReaderLayoutPolicy.bottomMenuOutsideTap(
                menuOpen: true), .dismissOnly)
    }
    func testOutsideTapPassesToBodyWhenNoMenu() {
        XCTAssertEqual(
            ReaderLayoutPolicy.bottomMenuOutsideTap(
                menuOpen: false), .passToBody)
    }
}
