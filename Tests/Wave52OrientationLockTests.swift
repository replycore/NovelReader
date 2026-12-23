import XCTest
import UIKit
@testable import NovelReader

/// D-88：屏幕方向锁定三档——掩码、文案范围、镜像与
/// 旧数据容错。
final class Wave52OrientationLockTests: XCTestCase {

    func testMasks() {
        XCTAssertEqual(OrientationLock.system.mask,
                       [.portrait, .landscapeLeft, .landscapeRight])
        XCTAssertEqual(OrientationLock.portrait.mask, .portrait)
        XCTAssertEqual(OrientationLock.landscape.mask, .landscape)
        // 跟随档不含倒置，与 Info.plist 声明一致
        XCTAssertFalse(OrientationLock.system.mask
            .contains(.portraitUpsideDown))
    }

    func testDetailTextStatesGlobalScope() {
        for lock in OrientationLock.allCases {
            XCTAssertTrue(lock.detailText.contains("全局"),
                          lock.rawValue)
        }
        XCTAssertTrue(OrientationLock.portrait.detailText
            .contains("宿主"))
    }

    func testMirrorRoundTripAndDefault() {
        let defaults = UserDefaults.standard
        let old = defaults.string(forKey: OrientationLock.defaultsKey)
        defer {
            if let old {
                defaults.set(old, forKey: OrientationLock.defaultsKey)
            } else {
                defaults.removeObject(
                    forKey: OrientationLock.defaultsKey)
            }
        }
        defaults.removeObject(forKey: OrientationLock.defaultsKey)
        XCTAssertEqual(OrientationLock.mirrored, .system)
        OrientationLock.landscape.mirror()
        XCTAssertEqual(OrientationLock.mirrored, .landscape)
        defaults.set("坏值", forKey: OrientationLock.defaultsKey)
        XCTAssertEqual(OrientationLock.mirrored, .system)
    }

    func testCodableRawValuesStable() throws {
        for lock in OrientationLock.allCases {
            let data = try JSONEncoder().encode(lock)
            XCTAssertEqual(
                try JSONDecoder().decode(
                    OrientationLock.self, from: data), lock)
        }
        XCTAssertEqual(OrientationLock.portrait.rawValue, "锁定竖屏")
    }
}
