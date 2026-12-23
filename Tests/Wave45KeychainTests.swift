import XCTest
@testable import NovelReader

/// D-81：key 丢失（先删后加不查状态）+ 失败无声。
final class Wave45KeychainTests: XCTestCase {
    func testSaveStep() {
        XCTAssertEqual(Keychain.saveStep(updateStatus: errSecSuccess),
                       .done)
        XCTAssertEqual(Keychain.saveStep(updateStatus: errSecItemNotFound),
                       .addNew)
        // 缺 entitlement 等失败绝不走先删后加
        XCTAssertEqual(Keychain.saveStep(updateStatus: -34018),
                       .fail(-34018))
    }

    func testPickKeySkipsEmptyAcrossGroups() {
        XCTAssertNil(Keychain.pickKey(from: []))
        XCTAssertNil(Keychain.pickKey(from: [nil, "", "  "]))
        XCTAssertEqual(Keychain.pickKey(from: [nil, "", "abc"]),
                       "abc")
        XCTAssertEqual(Keychain.pickKey(from: ["first", "second"]),
                       "first")
    }
}
