import XCTest
@testable import NovelReader

/// D-58 书籍信息编辑：规范化与待入架书应用逻辑。
final class Wave22BookInfoEditTests: XCTestCase {

    func testNormalizedTitleTrimsAndRejectsEmpty() {
        XCTAssertEqual(BookInfoEditLogic.normalizedTitle("  三体 \n"), "三体")
        XCTAssertNil(BookInfoEditLogic.normalizedTitle("   "))
        XCTAssertNil(BookInfoEditLogic.normalizedTitle(""))
    }

    func testNormalizedAuthorTrimsAndAllowsEmpty() {
        XCTAssertEqual(BookInfoEditLogic.normalizedAuthor(" 刘慈欣 "), "刘慈欣")
        XCTAssertEqual(BookInfoEditLogic.normalizedAuthor("  "), "")
    }

    func testApplyingEditsPreparedBook() {
        let groupID = UUID()
        let book = Book(title: "original", author: "", format: "txt",
                        fileName: "original.txt", totalChapters: 3)
        let edited = BookInfoEditLogic.applying(
            title: " 新书名 ", author: " 作者 ", groupID: groupID, to: book)
        XCTAssertEqual(edited?.title, "新书名")
        XCTAssertEqual(edited?.author, "作者")
        XCTAssertEqual(edited?.groupID, groupID)
        XCTAssertEqual(edited?.id, book.id)
        XCTAssertEqual(edited?.totalChapters, 3)
    }

    func testApplyingRejectsEmptyTitle() {
        let book = Book(title: "原名", author: "原作者", format: "epub",
                        fileName: "original.epub", totalChapters: 1)
        XCTAssertNil(BookInfoEditLogic.applying(
            title: " ", author: "", groupID: nil, to: book))
    }
}

/// D-58 网络搜封面解析/下载校验/裁剪几何（不真联网）
final class Wave22CoverSearchTests: XCTestCase {

    func testParseOpenverse() {
        let json = """
        {"results":[
          {"id":"a1","title":"封面一","url":"https://example.com/a.jpg",
           "thumbnail":"https://example.com/a-thumb.jpg"},
          {"id":"a2","title":"无图"},
          {"id":"a3","title":"坏链","url":"ftp://example.com/b.jpg"}
        ]}
        """
        let results = CoverSearchService.parseOpenverse(Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.title, "封面一")
        XCTAssertEqual(results.first?.source, "Openverse")
        XCTAssertEqual(results.first?.imageURL.absoluteString,
                       "https://example.com/a.jpg")
    }

    func testParseCommons() {
        let json = """
        {"query":{"pages":{
          "1":{"pageid":1,"title":"File:Cover.jpg","imageinfo":[
            {"url":"https://upload.wikimedia.org/c.jpg",
             "thumburl":"https://upload.wikimedia.org/c-thumb.jpg",
             "mime":"image/jpeg"}]},
          "2":{"pageid":2,"title":"File:Doc.pdf","imageinfo":[
            {"url":"https://upload.wikimedia.org/d.pdf",
             "mime":"application/pdf"}]}
        }}}
        """
        let results = CoverSearchService.parseCommons(Data(json.utf8))
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.title, "Cover.jpg")
        XCTAssertEqual(results.first?.source, "Wikimedia Commons")
    }

    func testSearchURLsEncodeQuery() {
        let url = CoverSearchService.openverseURL(query: "三体 封面")
        XCTAssertTrue(url?.absoluteString.contains("api.openverse.org")
                      == true)
        XCTAssertFalse(url?.absoluteString.contains(" ") == true)
        // + 必须 %2B：queryItems setter 不编码 +，服务端会
        // 把书名里的 + 解成空格（与 NRS rate 同类）
        let plus = CoverSearchService.bingURL(query: "C++ 入门")
        XCTAssertTrue(plus?.absoluteString
            .contains("q=C%2B%2B%20") == true,
            plus?.absoluteString ?? "nil")
        let commons = CoverSearchService.commonsURL(query: "三体")
        XCTAssertTrue(commons?.absoluteString
            .contains("commons.wikimedia.org") == true)
    }

    func testImageMagicValidation() {
        XCTAssertTrue(CoverSearchService.isImageData(
            Data([0xFF, 0xD8, 0xFF, 0xE0])))
        XCTAssertTrue(CoverSearchService.isImageData(
            Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])))
        XCTAssertTrue(CoverSearchService.isImageData(Data(
            "RIFFxxxxWEBP".utf8)))
        XCTAssertFalse(CoverSearchService.isImageData(
            Data("<html>404</html>".utf8)))
        XCTAssertFalse(CoverSearchService.isImageData(Data()))
    }

    func testCropRectCenterAndClamp() {
        let frame = CGSize(width: 280, height: 280 / CoverCropLogic.aspect)
        // 方图铺满竖框：可见宽按高算，居中裁剪
        let image = CGSize(width: 1000, height: 1000)
        let rect = CoverCropLogic.cropRect(
            imageSize: image, frameSize: frame, zoom: 1, offset: .zero)
        XCTAssertEqual(rect.height, 1000, accuracy: 0.5)
        XCTAssertEqual(rect.width, 1000 * CoverCropLogic.aspect,
                       accuracy: 0.5)
        XCTAssertEqual(rect.midX, 500, accuracy: 0.5)
        // 拖过头钳制：裁剪矩形不出图界
        let dragged = CoverCropLogic.cropRect(
            imageSize: image, frameSize: frame, zoom: 2,
            offset: CGSize(width: 9999, height: -9999))
        XCTAssertGreaterThanOrEqual(dragged.minX, 0)
        XCTAssertGreaterThanOrEqual(dragged.minY, 0)
        XCTAssertLessThanOrEqual(dragged.maxX, 1000.5)
        XCTAssertLessThanOrEqual(dragged.maxY, 1000.5)
        // 放大后可见区域变小
        let zoomed = CoverCropLogic.cropRect(
            imageSize: image, frameSize: frame, zoom: 2, offset: .zero)
        XCTAssertLessThan(zoomed.width, rect.width)
    }
}
