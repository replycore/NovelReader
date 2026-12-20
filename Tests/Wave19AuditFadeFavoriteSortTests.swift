import XCTest
@testable import NovelReader

/// 第十五波 D-54：十三/十四波审计修复回归 + 睡眠淡出
/// 策略 + 收藏判定 + 书架新排序。
final class Wave19AuditFadeFavoriteSortTests: XCTestCase {

    // MARK: 审计回归

    func testQuotedTitleStaysNarration() {
        // 带引号章名不得误用对话音色（两路计划都查）
        let chapter = Chapter(
            index: 0, title: "“走吧”",
            paragraphs: ["“你准备好了吗？我们该出发了。”她问道。"])
        var settings = TTSSettings()
        for prosodyEnabled in [true, false] {
            settings.prosody.enabled = prosodyEnabled
            let plan = ChapterSentencePlanner.plan(
                chapter: chapter, settings: settings, rules: [])
            XCTAssertEqual(plan.dialogueFlags.first, false,
                           "prosody=\(prosodyEnabled) 标题恒旁白")
            XCTAssertTrue(plan.dialogueFlags.contains(true),
                          "prosody=\(prosodyEnabled) 正文对话句仍对话")
        }
    }

    func testPlanFingerprintCoversMiddleParagraphs() {
        // 中间段同长改动也要换指纹（旧指纹只吃首尾+总字数）
        let settings = TTSSettings()
        let a = Chapter(index: 0, title: "第一章",
                        paragraphs: ["开头。", "中间甲。", "结尾。"])
        let b = Chapter(index: 0, title: "第一章",
                        paragraphs: ["开头。", "中间乙。", "结尾。"])
        XCTAssertNotEqual(
            ChapterSentencePlanner.fingerprint(
                chapter: a, settings: settings, rules: []),
            ChapterSentencePlanner.fingerprint(
                chapter: b, settings: settings, rules: []))
    }

    func testSearchCancellationInsideHugeChapter() {
        // 单章 300 段：取消检查在章内也要生效
        let chapter = Chapter(
            index: 0, title: "大章",
            paragraphs: Array(repeating: "雾桥夜话。", count: 300))
        var checks = 0
        let hits = BookSearch.search(
            chapters: [chapter], query: "雾桥", limit: 1000,
            shouldContinue: {
                checks += 1
                return checks <= 2
            })
        // 第 1 次查章首、第 2 次查第 128 段、第 3 次
        // 查第 256 段时取消：只出取消前已扫部分
        XCTAssertLessThan(hits.count, 300)
        XCTAssertGreaterThan(hits.count, 0)
    }

    func testNotesExportFileNameSafety() {
        // 控制字符/换行清洗、首尾点去除、超长截断
        XCTAssertEqual(
            NotesMarkdownExporter.fileName(bookTitle: "雾\n桥"),
            "雾_桥-笔记.md")
        XCTAssertEqual(
            NotesMarkdownExporter.fileName(bookTitle: "..雾桥.."),
            "雾桥-笔记.md")
        let long = NotesMarkdownExporter.fileName(
            bookTitle: String(repeating: "雾", count: 200))
        XCTAssertEqual(long.count, 60 + "-笔记.md".count)
        XCTAssertEqual(
            NotesMarkdownExporter.fileName(bookTitle: "..."),
            "未命名-笔记.md")
        // 标题换行单行化、笔记行首 # 转义
        let note = HighlightNote(
            bookID: UUID(), chapterIndex: 0, paragraphIndex: 0,
            chapterTitle: "第一章\n第二行", excerpt: "摘录",
            note: "# 不是标题")
        let md = NotesMarkdownExporter.markdown(
            bookTitle: "书\n名", author: "", notes: [note])
        XCTAssertTrue(md.hasPrefix("# 《书 名》笔记与收藏"))
        XCTAssertTrue(md.contains("## 第一章 第二行"))
        XCTAssertTrue(md.contains("\\# 不是标题"))
    }

    func testBackupOrphanKeepsSubdirectories() {
        // 孤儿判定本身不变；书目录裁剪只喂顶层文件，
        // images/pages 子目录文件不进 existing 即不删。
        // 这里锁定纯逻辑口径：顶层旧封面删、被引用保留
        let orphans = BackupLogic.orphanFiles(
            existing: ["custom-cover.jpg", "chapters.json",
                       "original.txt"],
            staged: ["chapters.json"],
            referenced: ["chapters.json", "original.txt"])
        XCTAssertEqual(orphans, ["custom-cover.jpg"])
    }

    // MARK: 睡眠淡出策略

    func testSleepFadeMinutePolicy() {
        XCTAssertEqual(
            SleepFadePolicy.minuteVolume(remaining: 60,
                                         enabled: true), 1)
        XCTAssertEqual(
            SleepFadePolicy.minuteVolume(remaining: 30,
                                         enabled: true), 1)
        XCTAssertEqual(
            SleepFadePolicy.minuteVolume(remaining: 15,
                                         enabled: true),
            0.5, accuracy: 0.001)
        XCTAssertEqual(
            SleepFadePolicy.minuteVolume(remaining: 0,
                                         enabled: true), 0)
        XCTAssertEqual(
            SleepFadePolicy.minuteVolume(remaining: -5,
                                         enabled: true), 0)
        // 关淡出恒满音量
        XCTAssertEqual(
            SleepFadePolicy.minuteVolume(remaining: 5,
                                         enabled: false), 1)
        XCTAssertTrue(SleepFadePolicy.isInMinuteFadeWindow(
            remaining: 30, enabled: true))
        XCTAssertFalse(SleepFadePolicy.isInMinuteFadeWindow(
            remaining: 31, enabled: true))
        XCTAssertFalse(SleepFadePolicy.isInMinuteFadeWindow(
            remaining: 10, enabled: false))
    }

    func testSleepFadeChapterPolicy() {
        // 最后一章最后一句：至多 5 秒、不超过句长一半
        XCTAssertEqual(
            SleepFadePolicy.chapterFadeDuration(
                audioDuration: 20, enabled: true,
                isFinalSleepChapter: true), 5)
        XCTAssertEqual(
            SleepFadePolicy.chapterFadeDuration(
                audioDuration: 4, enabled: true,
                isFinalSleepChapter: true), 2)
        // 非最后一章/关淡出/时长未知不淡出
        XCTAssertEqual(
            SleepFadePolicy.chapterFadeDuration(
                audioDuration: 20, enabled: true,
                isFinalSleepChapter: false), 0)
        XCTAssertEqual(
            SleepFadePolicy.chapterFadeDuration(
                audioDuration: 20, enabled: false,
                isFinalSleepChapter: true), 0)
        XCTAssertEqual(
            SleepFadePolicy.chapterFadeDuration(
                audioDuration: 0, enabled: true,
                isFinalSleepChapter: true), 0)
    }

    func testSleepFadeSettingsCompatAndReset() throws {
        // 默认开；旧 JSON 无字段取默认开
        XCTAssertTrue(TTSSettings().sleepFadeEnabled)
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(old.sleepFadeEnabled)
        // 关后往返保留；恢复默认回开
        var settings = TTSSettings()
        settings.sleepFadeEnabled = false
        let decoded = try JSONDecoder().decode(
            TTSSettings.self,
            from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.sleepFadeEnabled)
        settings.resetToDefaultsKeepingVoice()
        XCTAssertTrue(settings.sleepFadeEnabled)
        // 类型不符容错回默认，不整包失败
        let bad = try JSONDecoder().decode(
            TTSSettings.self,
            from: Data(#"{"sleepFadeEnabled":"yes"}"#.utf8))
        XCTAssertTrue(bad.sleepFadeEnabled)
    }

    // MARK: 段落收藏

    func testFavoriteToggleDecision() {
        let bookID = UUID()
        XCTAssertEqual(
            FavoriteToggleLogic.decision(existing: nil),
            .createFavorite)
        var highlight = HighlightNote(
            bookID: bookID, chapterIndex: 0, paragraphIndex: 1,
            chapterTitle: "章", excerpt: "段")
        XCTAssertEqual(
            FavoriteToggleLogic.decision(existing: highlight),
            .markFavorite)
        highlight.isFavorite = true
        XCTAssertEqual(
            FavoriteToggleLogic.decision(existing: highlight),
            .unmarkKeepHighlight)
        var pure = highlight
        pure.hasHighlight = false
        XCTAssertEqual(
            FavoriteToggleLogic.decision(existing: pure),
            .deletePureFavorite)
    }

    func testFavoriteNoteOldJSONAndExport() throws {
        // 旧笔记 JSON 无收藏字段：划线/未收藏
        let old = try JSONDecoder().decode(
            HighlightNote.self,
            from: Data(#"{"chapterIndex":2,"excerpt":"旧摘录"}"#.utf8))
        XCTAssertFalse(old.isFavorite)
        XCTAssertTrue(old.hasHighlight)
        // 纯收藏导出只标收藏不写颜色；收藏+划线两者都写
        let bookID = UUID()
        let pure = HighlightNote(
            bookID: bookID, chapterIndex: 0, paragraphIndex: 0,
            chapterTitle: "第一章", excerpt: "收藏段",
            isFavorite: true, hasHighlight: false)
        let both = HighlightNote(
            bookID: bookID, chapterIndex: 0, paragraphIndex: 1,
            chapterTitle: "第一章", excerpt: "双标段",
            color: .green, isFavorite: true, hasHighlight: true)
        let md = NotesMarkdownExporter.markdown(
            bookTitle: "雾桥", author: "", notes: [pure, both])
        XCTAssertTrue(md.contains("- 收藏 · "))
        XCTAssertTrue(md.contains("- 收藏 · 划线颜色：绿 · "))
        // 往返保留标记（备份同路）
        let decoded = try JSONDecoder().decode(
            HighlightNote.self,
            from: JSONEncoder().encode(pure))
        XCTAssertTrue(decoded.isFavorite)
        XCTAssertFalse(decoded.hasHighlight)
    }

    // MARK: 书架排序

    private func book(_ title: String, addedDaysAgo: Double,
                      characters: Int = 0,
                      lastReadDaysAgo: Double? = nil) -> Book {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        return Book(
            title: title, author: "", format: "txt",
            fileName: "original.txt",
            addedAt: now.addingTimeInterval(-addedDaysAgo * 86_400),
            lastReadAt: lastReadDaysAgo.map {
                now.addingTimeInterval(-$0 * 86_400)
            },
            totalChapters: 10, totalCharacters: characters)
    }

    func testShelfSortRecentAddedAndCharacters() {
        let books = [
            book("旧书", addedDaysAgo: 10, characters: 500_000),
            book("新书", addedDaysAgo: 1, characters: 10_000),
            book("中书", addedDaysAgo: 5, characters: 100_000),
            book("未知字数", addedDaysAgo: 0, characters: 0),
        ]
        XCTAssertEqual(
            ShelfSortLogic.sorted(books, by: .recentAdded)
                .map(\.title),
            ["未知字数", "新书", "中书", "旧书"])
        // 字数两档：未知字数都排最后，不冒充最少/最多
        XCTAssertEqual(
            ShelfSortLogic.sorted(books, by: .charactersDesc)
                .map(\.title),
            ["旧书", "中书", "新书", "未知字数"])
        XCTAssertEqual(
            ShelfSortLogic.sorted(books, by: .charactersAsc)
                .map(\.title),
            ["新书", "中书", "旧书", "未知字数"])
    }

    func testShelfSortRecentAndTitleTieBreak() {
        let books = [
            book("乙", addedDaysAgo: 1),
            book("甲", addedDaysAgo: 5, lastReadDaysAgo: 2),
            book("丙", addedDaysAgo: 3, lastReadDaysAgo: 1),
        ]
        // 最近阅读：读过的在前按时间，未读最后
        XCTAssertEqual(
            ShelfSortLogic.sorted(books, by: .recent).map(\.title),
            ["丙", "甲", "乙"])
        let byTitle = ShelfSortLogic.sorted(books, by: .title)
        XCTAssertEqual(Set(byTitle.map(\.title)), ["甲", "乙", "丙"])
        XCTAssertEqual(byTitle.map(\.title),
                       ShelfSortLogic.sorted(
                           Array(books.reversed()), by: .title)
                           .map(\.title))
    }

    func testShelfSortLegacyJSONMapping() throws {
        // 旧「导入时间」映射最近添加，不丢排序偏好
        let legacy = try JSONDecoder().decode(
            ShelfSettings.self,
            from: Data(#"{"sort":"导入时间"}"#.utf8))
        XCTAssertEqual(legacy.sort, .recentAdded)
        // 新档往返；未知值容错回最近阅读不整包失败
        var settings = ShelfSettings()
        settings.sort = .charactersDesc
        let decoded = try JSONDecoder().decode(
            ShelfSettings.self,
            from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.sort, .charactersDesc)
        let unknown = try JSONDecoder().decode(
            ShelfSettings.self,
            from: Data(#"{"sort":"不存在的排序"}"#.utf8))
        XCTAssertEqual(unknown.sort, .recent)
    }
}
