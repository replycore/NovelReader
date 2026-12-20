import XCTest
@testable import NovelReader

/// 第十二波 D-50：WiFi 传书解析 / 书架分组 / 封面字段 /
/// 每日阅读目标（UI 与真机局域网验收）。
final class Wave15ShelfWiFiTests: XCTestCase {

    // MARK: WiFi HTTP / multipart 解析

    func testParseHead() {
        let raw = Data("POST /upload HTTP/1.1\r\nHost: 192.168.1.2\r\nContent-Type: multipart/form-data; boundary=abc\r\nContent-Length: 5\r\n\r\nhello".utf8)
        let head = WiFiHTTP.parseHead(raw)
        XCTAssertEqual(head?.method, "POST")
        XCTAssertEqual(head?.path, "/upload")
        XCTAssertEqual(head?.headers["content-length"], "5")
        XCTAssertEqual(WiFiHTTP.boundary(
            contentType: head?.headers["content-type"]), "abc")
        XCTAssertNil(WiFiHTTP.parseHead(Data("GET / HTTP/1.1\r\n".utf8)))
    }

    func testMultipartParts() {
        var body = Data()
        body.append(Data("--abc\r\nContent-Disposition: form-data; name=\"file\"; filename=\"雾桥.txt\"\r\nContent-Type: text/plain\r\n\r\n".utf8))
        body.append(Data("正文内容".utf8))
        body.append(Data("\r\n--abc\r\nContent-Disposition: form-data; name=\"file\"; filename=\"b.epub\"\r\n\r\n".utf8))
        body.append(Data([0x50, 0x4B, 0x03, 0x04]))
        body.append(Data("\r\n--abc--\r\n".utf8))
        let parts = WiFiHTTP.multipartParts(body: body, boundary: "abc")
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0].filename, "雾桥.txt")
        XCTAssertEqual(String(data: parts[0].data, encoding: .utf8), "正文内容")
        XCTAssertEqual(parts[1].filename, "b.epub")
        XCTAssertEqual(parts[1].data, Data([0x50, 0x4B, 0x03, 0x04]))
    }

    func testMultipartBinaryWithCRLFPreserved() {
        // 二进制内容含 \r\n 不被段尾裁剪误伤（只裁分隔前一对）
        var body = Data("--x\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.cbz\"\r\n\r\n".utf8)
        let payload = Data([0x00, 0x0D, 0x0A, 0xFF, 0x0D, 0x0A])
        body.append(payload)
        body.append(Data("\r\n--x--".utf8))
        let parts = WiFiHTTP.multipartParts(body: body, boundary: "x")
        XCTAssertEqual(parts.first?.data, payload)
    }

    func testFilenameSanitizeAndSupport() {
        XCTAssertEqual(WiFiHTTP.sanitizedFilename("../../etc/passwd.txt"),
                       "passwd.txt")
        XCTAssertEqual(WiFiHTTP.sanitizedFilename("C:\\books\\a.txt"), "a.txt")
        XCTAssertNil(WiFiHTTP.sanitizedFilename(".hidden.txt"))
        XCTAssertNil(WiFiHTTP.sanitizedFilename(""))
        XCTAssertTrue(WiFiHTTP.isSupportedBook(filename: "A.EPUB"))
        XCTAssertFalse(WiFiHTTP.isSupportedBook(filename: "a.exe"))
        XCTAssertFalse(WiFiHTTP.isSupportedBook(filename: "a"))
    }

    func testUploadPageEscapesMessage() {
        let page = WiFiHTTP.uploadPage(message: "<script>alert(1)</script>")
        XCTAssertFalse(page.contains("<script>alert"))
        XCTAssertTrue(page.contains("&lt;script&gt;"))
        XCTAssertTrue(page.contains("multipart/form-data"))
    }

    // MARK: 分组逻辑

    func testGroupNameRules() {
        XCTAssertNil(BookGroupLogic.normalizedName("  "))
        XCTAssertEqual(BookGroupLogic.normalizedName(" 武侠 "), "武侠")
        XCTAssertEqual(BookGroupLogic.normalizedName(
            String(repeating: "长", count: 30))?.count, 20)
        let groups = [BookGroup(name: "武侠")]
        XCTAssertTrue(BookGroupLogic.isDuplicate(name: "武侠", in: groups))
        XCTAssertFalse(BookGroupLogic.isDuplicate(
            name: "武侠", in: groups, excluding: groups[0].id))
    }

    func testGroupBooksDanglingFallsToUngrouped() {
        let group = BookGroup(name: "武侠")
        var inGroup = Book(title: "甲", author: "", format: "txt",
                           fileName: "original.txt", totalChapters: 1)
        inGroup.groupID = group.id
        var dangling = Book(title: "乙", author: "", format: "txt",
                            fileName: "original.txt", totalChapters: 1)
        dangling.groupID = UUID()  // 分组已删的悬空引用
        let plain = Book(title: "丙", author: "", format: "txt",
                         fileName: "original.txt", totalChapters: 1)
        let books = [inGroup, dangling, plain]
        XCTAssertEqual(BookGroupLogic.books(in: group.id, from: books,
                                            groups: [group]).map(\.title),
                       ["甲"])
        XCTAssertEqual(Set(BookGroupLogic.books(in: nil, from: books,
                                                groups: [group]).map(\.title)),
                       ["乙", "丙"])
    }

    func testBookOldJSONWithoutGroupCover() throws {
        // 旧 library.json 无 groupID/customCoverFileName 不丢书
        let json = """
        {"id":"\(UUID().uuidString)","title":"旧书","author":"",
         "format":"txt","fileName":"original.txt","totalChapters":3}
        """
        let book = try JSONDecoder().decode(Book.self,
                                            from: Data(json.utf8))
        XCTAssertNil(book.groupID)
        XCTAssertNil(book.customCoverFileName)
        // 新字段往返
        var updated = book
        updated.groupID = UUID()
        updated.customCoverFileName = "custom-cover.jpg"
        let decoded = try JSONDecoder().decode(
            Book.self, from: JSONEncoder().encode(updated))
        XCTAssertEqual(decoded.groupID, updated.groupID)
        XCTAssertEqual(decoded.customCoverFileName, "custom-cover.jpg")
    }

    // MARK: 每日目标

    func testDailyGoalProgressAndAchieve() {
        XCTAssertEqual(DailyGoalLogic.progress(
            todaySeconds: 900, goalMinutes: 30), 0.5, accuracy: 0.001)
        XCTAssertEqual(DailyGoalLogic.progress(
            todaySeconds: 99999, goalMinutes: 30), 1)
        XCTAssertFalse(DailyGoalLogic.isAchieved(
            todaySeconds: 1799, goalMinutes: 30))
        XCTAssertTrue(DailyGoalLogic.isAchieved(
            todaySeconds: 1800, goalMinutes: 30))
        XCTAssertEqual(DailyGoalLogic.clampedGoal(1), 5)
        XCTAssertEqual(DailyGoalLogic.clampedGoal(999), 240)
    }

    func testDailyLogAccumulateAndPrune() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day1 = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 20, hour: 23))!
        let day2 = calendar.date(byAdding: .hour, value: 2, to: day1)!
        var logs = DailyGoalLogic.adding(seconds: 600, to: [], at: day1,
                                         calendar: calendar)
        logs = DailyGoalLogic.adding(seconds: 300, to: logs, at: day1,
                                     calendar: calendar)
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs[0].seconds, 900)
        logs = DailyGoalLogic.adding(seconds: 60, to: logs, at: day2,
                                     calendar: calendar)
        XCTAssertEqual(logs.count, 2)  // 跨自然日分开记
        XCTAssertEqual(DailyGoalLogic.seconds(
            on: DailyGoalLogic.dayKey(for: day2, calendar: calendar),
            in: logs), 60)
        // 100 天前的记录被裁剪
        let old = DailyReadingLog(dayKey: "2026-09-01", seconds: 60)
        let pruned = DailyGoalLogic.adding(seconds: 1, to: [old], at: day1,
                                           calendar: calendar)
        XCTAssertFalse(pruned.contains { $0.dayKey == "2026-09-01" })
    }

    func testBackupManifestOldJSON() throws {
        // 旧备份清单无 groups/目标字段可解码（导入保持本机值）
        let manifest = BackupManifest()
        let data = try JSONEncoder().encode(manifest)
        var object = try JSONSerialization.jsonObject(with: data)
            as! [String: Any]
        object.removeValue(forKey: "groups")
        object.removeValue(forKey: "dailyGoalMinutes")
        object.removeValue(forKey: "dailyLogs")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(BackupManifest.self,
                                               from: stripped)
        XCTAssertNil(decoded.groups)
        XCTAssertNil(decoded.dailyGoalMinutes)
    }
}
