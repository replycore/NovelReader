import XCTest
@testable import NovelReader

/// D-148：设置页滑动卡顿——播放器弱引用不订阅
/// 发布、扫盘纯函数口径
final class Wave107SettingsScrollPerfTests: XCTestCase {

    @MainActor
    func testPlayerReferenceIsWeakAndIdentity() {
        var player: AzureTTSPlayer? = AzureTTSPlayer()
        let ref = TTSPlayerReference(player)
        XCTAssertTrue(ref.player === player)
        player = nil
        // 弱引用不延长生命周期：App StateObject
        // 释放后设置页取到 nil，调用安全空转
        XCTAssertNil(ref.player)
    }

    func testPlayerReferenceDefaultEmpty() {
        XCTAssertNil(TTSPlayerReference().player)
    }

    func testDirectoryBytesCountsRegularFilesOnly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(
            at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(repeating: 1, count: 100).write(
            to: dir.appendingPathComponent("a.bin"))
        try Data(repeating: 2, count: 50).write(
            to: sub.appendingPathComponent("b.bin"))
        XCTAssertEqual(
            LibraryStore.directoryBytes(at: dir), 150)
        XCTAssertEqual(LibraryStore.directoryBytes(
            at: dir.appendingPathComponent("missing")), 0)
    }
}
