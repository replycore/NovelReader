import XCTest
@testable import NovelReader

/// D-111：灵动岛/锁屏听书 Live Activity。封面小图
/// 限字节（超限占位）、占位色板下标夹取；扩展结构
/// 与真机显示属实验，签名后验。
final class Wave70LiveActivityTests: XCTestCase {
    func testCoverAcceptedWithinLimit() {
        let small = Data(repeating: 1, count: 100)
        XCTAssertEqual(ListeningCoverPolicy.accepted(small),
                       small)
        let atLimit = Data(
            repeating: 1, count: ListeningCoverPolicy.maxBytes)
        XCTAssertEqual(ListeningCoverPolicy.accepted(atLimit),
                       atLimit)
    }

    func testCoverRejectedOverLimitOrEmpty() {
        XCTAssertNil(ListeningCoverPolicy.accepted(nil))
        XCTAssertNil(ListeningCoverPolicy.accepted(Data()))
        XCTAssertNil(ListeningCoverPolicy.accepted(Data(
            repeating: 1,
            count: ListeningCoverPolicy.maxBytes + 1)))
    }

    func testPaletteIndexClamped() {
        XCTAssertEqual(ListeningCoverPolicy.paletteIndex(seed: 0), 0)
        XCTAssertEqual(ListeningCoverPolicy.paletteIndex(seed: 6), 0)
        XCTAssertEqual(ListeningCoverPolicy.paletteIndex(seed: -1), 1)
        XCTAssertEqual(ListeningCoverPolicy.palette.count, 6)
    }

    func testAttributesCodableRoundTrip() throws {
        let attributes = ListeningActivityAttributes(
            bookTitle: "天道方程式", coverSeed: 2,
            coverJPEG: Data([0xFF, 0xD8]))
        let data = try JSONEncoder().encode(attributes)
        let decoded = try JSONDecoder().decode(
            ListeningActivityAttributes.self, from: data)
        XCTAssertEqual(decoded.bookTitle, "天道方程式")
        XCTAssertEqual(decoded.coverSeed, 2)
        XCTAssertEqual(decoded.coverJPEG, Data([0xFF, 0xD8]))
        let state = ListeningActivityAttributes.ContentState(
            chapterTitle: "第一章", isPlaying: true,
            sentenceIndex: 3, sentenceCount: 40)
        let stateData = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(
            ListeningActivityAttributes.ContentState.self,
            from: stateData), state)
    }
}
