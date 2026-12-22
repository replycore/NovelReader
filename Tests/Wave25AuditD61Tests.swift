import XCTest
@testable import NovelReader

/// D-61 审计：孤儿目录判定、下载上限累积、搜图 https 升级。
final class Wave25AuditD61Tests: XCTestCase {

    func testOrphanBookDirsOnlyUnknownUUID() {
        let known = UUID(), orphan = UUID()
        let names = [known.uuidString, orphan.uuidString,
                     "not-a-uuid", ".hidden"]
        XCTAssertEqual(
            LibraryStore.orphanBookDirNames(
                dirNames: names, libraryIDs: [known]),
            [orphan.uuidString])
    }

    func testCappedAppendStopsAtLimit() {
        var data = Data()
        XCTAssertTrue(CoverSearchService.cappedAppend(
            &data, byte: 1, limit: 2))
        XCTAssertTrue(CoverSearchService.cappedAppend(
            &data, byte: 2, limit: 2))
        XCTAssertFalse(CoverSearchService.cappedAppend(
            &data, byte: 3, limit: 2))
        XCTAssertEqual(data.count, 2)
    }

    func testOpenverseAndCommonsUpgradeHTTP() {
        let openverse = CoverSearchService.parseOpenverse(Data("""
        {"results":[{"id":"1","title":"t",
        "url":"http://example.com/a.jpg",
        "thumbnail":"http://example.com/b.jpg"}]}
        """.utf8))
        XCTAssertEqual(openverse.first?.imageURL.scheme, "https")
        XCTAssertEqual(openverse.first?.thumbnailURL.scheme, "https")
        let commons = CoverSearchService.parseCommons(Data("""
        {"query":{"pages":{"1":{"pageid":1,"title":"File:a.jpg",
        "imageinfo":[{"url":"http://example.com/a.jpg",
        "thumburl":"http://example.com/b.jpg",
        "mime":"image/jpeg"}]}}}}
        """.utf8))
        XCTAssertEqual(commons.first?.imageURL.scheme, "https")
        XCTAssertEqual(commons.first?.thumbnailURL.scheme, "https")
    }
}
