import XCTest
@testable import NovelReader

/// D-86：WiFi 传书页书架管理纯逻辑（表单/查询解析、书架页
/// 渲染转义、下载文件名与 Content-Disposition）。
final class Wave50WiFiShelfManageTests: XCTestCase {

    func testParsePathQueryAndForm() {
        let (path, query) = WiFiHTTP.parsePathQuery(
            "/download?id=ABC-123&msg=%E5%B7%B2%E5%88%A0%E9%99%A4")
        XCTAssertEqual(path, "/download")
        XCTAssertEqual(query["id"], "ABC-123")
        XCTAssertEqual(query["msg"], "已删除")
        XCTAssertEqual(WiFiHTTP.parsePathQuery("/").path, "/")
        XCTAssertTrue(WiFiHTTP.parsePathQuery("/").query.isEmpty)

        let form = WiFiHTTP.parseFormEncoded(
            "id=x&title=%E5%A4%A9%E9%81%93+%E6%96%B9%E7%A8%8B&author=&flag")
        XCTAssertEqual(form["title"], "天道 方程")
        XCTAssertEqual(form["author"], "")
        XCTAssertEqual(form["flag"], "")
        // 值里带 = 不截断
        XCTAssertEqual(WiFiHTTP.parseFormEncoded("a=b=c")["a"], "b=c")
    }

    func testShelfPageListsBooksEscaped() {
        let book = WiFiBookEntry(
            id: UUID(), title: "<script>天道</script>", author: "O'Brien",
            format: "txt", sizeBytes: 2 * 1024 * 1024,
            currentChapter: 2, totalChapters: 881, progress: 0.003,
            hasCover: true)
        let page = WiFiHTTP.uploadPage(books: [book])
        XCTAssertTrue(page.contains("书架管理（1 本）"))
        XCTAssertTrue(page.contains("&lt;script&gt;天道&lt;/script&gt;"))
        XCTAssertFalse(page.contains("<script>天道"))
        XCTAssertTrue(page.contains("O&#39;Brien"))
        XCTAssertTrue(page.contains("/download?id=\(book.id.uuidString)"))
        XCTAssertTrue(page.contains("/cover?id=\(book.id.uuidString)"))
        XCTAssertTrue(page.contains("action=\"/delete\""))
        XCTAssertTrue(page.contains("confirm("))
        XCTAssertTrue(page.contains("action=\"/edit\""))
        XCTAssertTrue(page.contains("TXT · 2.0 MB · 第 3/881 章 · 0%"))
        // 上传区保留 + 无鉴权明示含删除
        XCTAssertTrue(page.contains("action=\"/upload\""))
        XCTAssertTrue(page.contains("下载、改名与删除"))
        // 空书架
        XCTAssertTrue(WiFiHTTP.uploadPage().contains("书架暂无书籍"))
    }

    func testDownloadFilenameAndDisposition() {
        XCTAssertEqual(WiFiHTTP.downloadFilename(
            title: "天道/方程式:校对", format: "TXT"),
            "天道 方程式 校对.txt")
        XCTAssertEqual(WiFiHTTP.downloadFilename(title: "  ", format: "epub"),
                       "book.epub")
        XCTAssertEqual(WiFiHTTP.downloadFilename(
            title: ".hidden", format: "txt"), "book.txt")
        XCTAssertEqual(WiFiHTTP.downloadFilename(
            title: String(repeating: "天", count: 100), format: "txt").count,
            84)
        let disposition = WiFiHTTP.contentDisposition(
            filename: "天道.txt")
        XCTAssertTrue(disposition.hasPrefix("attachment; filename=\""))
        XCTAssertTrue(disposition.contains(
            "filename*=UTF-8''%E5%A4%A9%E9%81%93.txt"))
    }
}
