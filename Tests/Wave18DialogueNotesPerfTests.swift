import XCTest
@testable import NovelReader

/// 第十四波 D-53：对话多音色 / 笔记 Markdown 导出 /
/// 大书性能（搜索取消、计划对话标记）。
final class Wave18DialogueNotesPerfTests: XCTestCase {

    // MARK: 对话判定

    func testDialogueVoiceClassification() {
        // 纯对话、归属+对话（引号占大半）归对话
        XCTAssertTrue(DialogueAnalyzer.usesDialogueVoice("“你准备好了吗？”"))
        XCTAssertTrue(DialogueAnalyzer.usesDialogueVoice(
            "他说：“你准备好了吗？我们该出发了。”"))
        XCTAssertTrue(DialogueAnalyzer.usesDialogueVoice(
            "「走吧，天快黑了。」"))
        // 纯旁白、短引语+长旁白归旁白
        XCTAssertFalse(DialogueAnalyzer.usesDialogueVoice(
            "房间里空无一人，只有钟声。"))
        XCTAssertFalse(DialogueAnalyzer.usesDialogueVoice(
            "“走。”他转身离开房间，穿过长长的走廊。"))
        XCTAssertFalse(DialogueAnalyzer.usesDialogueVoice("第一章 雾桥"))
        XCTAssertFalse(DialogueAnalyzer.usesDialogueVoice(""))
        // 占比口径
        XCTAssertEqual(DialogueAnalyzer.quotedRatio("“abcd”ef"),
                       4.0 / 6.0, accuracy: 0.001)
        XCTAssertEqual(DialogueAnalyzer.quotedRatio("没有引号"), 0)
        // 嵌套引号内仍算对话
        XCTAssertTrue(DialogueAnalyzer.usesDialogueVoice(
            "“他说‘走吧’，然后就走了。”"))
    }

    func testSynthesisSettingsDialogueSwitch() {
        var settings = TTSSettings()
        settings.voice = "zh-CN-XiaoxiaoNeural"
        settings.customVoiceName = "custom-voice"
        settings.azureStyle = "cheerful"
        // 默认关：对话句也原样
        XCTAssertEqual(settings.synthesisSettings(isDialogue: true)
            .effectiveVoice, "custom-voice")
        settings.dialogueVoiceEnabled = true
        settings.dialogueVoice = "zh-CN-YunxiNeural"
        let dialogue = settings.synthesisSettings(isDialogue: true)
        XCTAssertEqual(dialogue.effectiveVoice, "zh-CN-YunxiNeural")
        XCTAssertEqual(dialogue.azureStyle, "") // 风格只作用旁白
        let narration = settings.synthesisSettings(isDialogue: false)
        XCTAssertEqual(narration.effectiveVoice, "custom-voice")
        XCTAssertEqual(narration.azureStyle, "cheerful")
        // 导入引擎不支持：原样返回不假装
        settings.engine = .nrs
        XCTAssertEqual(settings.synthesisSettings(isDialogue: true)
            .effectiveVoice, "custom-voice")
    }

    func testDialogueSettingsOldJSONAndReset() throws {
        // 旧 JSON 无对话字段取默认（关 + 云希）
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(old.dialogueVoiceEnabled)
        XCTAssertEqual(old.dialogueVoice, "zh-CN-YunxiNeural")
        // 新字段往返
        var settings = TTSSettings()
        settings.dialogueVoiceEnabled = true
        settings.dialogueVoice = "zh-CN-YunyangNeural"
        let decoded = try JSONDecoder().decode(
            TTSSettings.self,
            from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.dialogueVoiceEnabled)
        XCTAssertEqual(decoded.dialogueVoice, "zh-CN-YunyangNeural")
        // 恢复默认：开关回关，对话音色选择保留（同旁白音色）
        settings.resetToDefaultsKeepingVoice()
        XCTAssertFalse(settings.dialogueVoiceEnabled)
        XCTAssertEqual(settings.dialogueVoice, "zh-CN-YunyangNeural")
    }

    func testDialogueCacheKeySeparation() {
        var settings = TTSSettings()
        settings.dialogueVoiceEnabled = true
        let text = "“走吧。”"
        let narrationKey = TTSAudioCache.key(
            text: text,
            settings: settings.synthesisSettings(isDialogue: false),
            engineFingerprint: "azure:eastasia")
        let dialogueKey = TTSAudioCache.key(
            text: text,
            settings: settings.synthesisSettings(isDialogue: true),
            engineFingerprint: "azure:eastasia")
        XCTAssertNotEqual(narrationKey, dialogueKey)
    }

    func testPlanDialogueFlagsAligned() {
        let chapter = Chapter(index: 0, title: "第一章", paragraphs: [
            "他推开门，房间里空无一人。",
            "“你准备好了吗？我们该出发了。”她问道。",
        ])
        var settings = TTSSettings()
        for prosodyEnabled in [true, false] {
            settings.prosody.enabled = prosodyEnabled
            let plan = ChapterSentencePlanner.plan(
                chapter: chapter, settings: settings, rules: [])
            XCTAssertEqual(plan.dialogueFlags.count,
                           plan.sentences.count)
            XCTAssertTrue(plan.dialogueFlags.contains(true),
                          "prosody=\(prosodyEnabled) 应有对话句")
            XCTAssertTrue(plan.dialogueFlags.contains(false),
                          "prosody=\(prosodyEnabled) 应有旁白句")
            // 标题句恒旁白
            XCTAssertEqual(plan.dialogueFlags.first, false)
        }
    }

    // MARK: 笔记 Markdown 导出

    func testNotesMarkdownExport() {
        let bookID = UUID()
        let later = HighlightNote(
            bookID: bookID, chapterIndex: 1, paragraphIndex: 0,
            chapterTitle: "第二章", excerpt: "后章摘录",
            color: .green, note: "")
        let earlier = HighlightNote(
            bookID: bookID, chapterIndex: 0, paragraphIndex: 2,
            chapterTitle: "第一章 #雾", excerpt: "第一行\n第二行",
            color: .yellow, note: "我的想法")
        let md = NotesMarkdownExporter.markdown(
            bookTitle: "雾桥夜话", author: "某作者",
            notes: [later, earlier]) // 乱序输入按章序输出
        XCTAssertTrue(md.hasPrefix("# 《雾桥夜话》笔记与收藏"))
        XCTAssertTrue(md.contains("作者：某作者"))
        XCTAssertTrue(md.contains("共 2 条"))
        XCTAssertTrue(md.contains("## 第一章 \\#雾")) // 标题转义
        XCTAssertTrue(md.contains("> 第一行\n> 第二行"))
        XCTAssertTrue(md.contains("我的想法"))
        XCTAssertTrue(md.contains("划线颜色：黄"))
        let firstPos = md.range(of: "第一行")!.lowerBound
        let secondPos = md.range(of: "后章摘录")!.lowerBound
        XCTAssertLessThan(firstPos, secondPos)
        // 空笔记不崩
        let empty = NotesMarkdownExporter.markdown(
            bookTitle: "空书", author: "", notes: [])
        XCTAssertTrue(empty.contains("共 0 条"))
        // 文件名清洗
        XCTAssertEqual(NotesMarkdownExporter.fileName(
            bookTitle: "a/b:c"), "a_b_c-笔记.md")
        XCTAssertEqual(NotesMarkdownExporter.fileName(
            bookTitle: "  "), "未命名-笔记.md")
    }

    // MARK: 大书性能

    func testSearchCancellation() {
        let chapters = (0..<50).map {
            Chapter(index: $0, title: "第\($0)章",
                    paragraphs: ["雾桥夜话，钟声响起。"])
        }
        // 立即取消：第一章前就停，无结果
        let cancelled = BookSearch.search(
            chapters: chapters, query: "雾桥",
            shouldContinue: { false })
        XCTAssertTrue(cancelled.isEmpty)
        // 中途取消：只出已扫部分
        var checks = 0
        let partial = BookSearch.search(
            chapters: chapters, query: "雾桥",
            shouldContinue: {
                checks += 1
                return checks <= 3
            })
        XCTAssertEqual(partial.count, 3)
        // 不取消全量（上限内）
        let full = BookSearch.search(chapters: chapters, query: "雾桥")
        XCTAssertEqual(full.count, 50)
    }
}
