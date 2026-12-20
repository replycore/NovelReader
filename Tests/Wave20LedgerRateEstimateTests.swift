import XCTest
@testable import NovelReader

/// 第十六波 D-55：D-54 记账四项修复 + 倍速快捷档 +
/// 章节字数/预计时长。双击收藏去掉无逻辑面（手势层），
/// 收藏判定沿用 Wave19。
final class Wave20LedgerRateEstimateTests: XCTestCase {

    // MARK: 同音色不失效

    func testSameVoiceDialogueNotDistinct() {
        var settings = TTSSettings()
        settings.dialogueVoiceEnabled = true
        settings.voice = "zh-CN-XiaoxiaoNeural"
        settings.dialogueVoice = "zh-CN-XiaoxiaoNeural"
        settings.azureStyle = ""
        XCTAssertFalse(settings.dialogueVoiceIsDistinct)
        // 对话句合成设置与旁白完全一致（缓存不分键）
        XCTAssertEqual(settings.synthesisSettings(isDialogue: true),
                       settings)
        // 有情感风格时对话清风格，确有差异
        settings.azureStyle = "cheerful"
        XCTAssertTrue(settings.dialogueVoiceIsDistinct)
        XCTAssertEqual(
            settings.synthesisSettings(isDialogue: true).azureStyle, "")
        // 不同音色 distinct
        settings.azureStyle = ""
        settings.dialogueVoice = "zh-CN-YunxiNeural"
        XCTAssertTrue(settings.dialogueVoiceIsDistinct)
        // 关开关 / 导入引擎不 distinct
        settings.dialogueVoiceEnabled = false
        XCTAssertFalse(settings.dialogueVoiceIsDistinct)
        settings.dialogueVoiceEnabled = true
        settings.engine = .nrs
        XCTAssertFalse(settings.dialogueVoiceIsDistinct)
    }

    // MARK: 备份剥悬空背景引用

    func testStrippingMissingBackgrounds() {
        var resolver = ReaderSettingsResolver()
        resolver.global.backgroundImageName = "gone.jpg"
        var own = ReaderSettings()
        own.backgroundImageName = "kept.jpg"
        resolver.perBook["b1"] = own
        var presetSettings = ReaderSettings()
        presetSettings.backgroundImageName = "../evil.jpg"
        let presets = [ReaderPreset(name: "p", settings: presetSettings)]
        let stripped = BackupLogic.strippingMissingBackgrounds(
            resolver: resolver, presets: presets,
            existing: ["kept.jpg"])
        XCTAssertNil(stripped.resolver?.global.backgroundImageName)
        XCTAssertEqual(
            stripped.resolver?.perBook["b1"]?.backgroundImageName,
            "kept.jpg")
        XCTAssertNil(stripped.presets.first?.settings.backgroundImageName)
        // 原 resolver 不被改（值类型拷贝）
        XCTAssertEqual(resolver.global.backgroundImageName, "gone.jpg")
    }

    // MARK: 历史段下标

    func testHistoryParagraphIndexRoundTripAndLegacy() throws {
        var entry = ListeningHistoryEntry(
            bookID: UUID(), bookTitle: "雾桥夜话", chapterIndex: 2,
            chapterTitle: "第三章", sentenceIndex: 5,
            paragraphIndex: 7, sentenceExcerpt: "他推开门。")
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(
            ListeningHistoryEntry.self, from: data)
        XCTAssertEqual(decoded.paragraphIndex, 7)
        // 旧记录无 paragraphIndex：nil 回退摘录匹配
        let legacy = """
        {"bookID":"\(entry.bookID.uuidString)","bookTitle":"雾桥夜话",
         "chapterIndex":2,"chapterTitle":"第三章","sentenceIndex":5,
         "sentenceExcerpt":"他推开门。","updatedAt":0}
        """
        let old = try JSONDecoder().decode(
            ListeningHistoryEntry.self, from: Data(legacy.utf8))
        XCTAssertNil(old.paragraphIndex)
        entry.paragraphIndex = nil
        XCTAssertNil(entry.paragraphIndex)
    }

    func testPlanParagraphIndicesBothPaths() {
        let chapter = Chapter(
            index: 0, title: "第一章",
            paragraphs: ["他推开门。房间里空无一人。", "她笑了。"])
        for prosodyOn in [true, false] {
            var settings = TTSSettings()
            settings.prosody.enabled = prosodyOn
            let plan = ChapterSentencePlanner.plan(
                chapter: chapter, settings: settings, rules: [])
            XCTAssertEqual(plan.paragraphIndices.count,
                           plan.sentences.count)
            XCTAssertEqual(plan.paragraphIndices.first, -1,
                           "标题句段下标 -1")
            XCTAssertTrue(plan.paragraphIndices.contains(0))
            XCTAssertEqual(plan.paragraphIndices.last, 1)
        }
        // 过滤改写后段下标仍对位（旧摘录匹配会失效的场景）
        var settings = TTSSettings()
        let rule = FilterRule(keyword: "推开门", action: .replace,
                              replacement: "推开窗")
        let plan = ChapterSentencePlanner.plan(
            chapter: chapter, settings: settings, rules: [rule])
        let rewritten = plan.sentences.firstIndex {
            $0.contains("推开窗")
        }
        XCTAssertNotNil(rewritten)
        XCTAssertEqual(plan.paragraphIndices[rewritten!], 0)
    }

    // MARK: 倍速档

    func testSpeechRatePresets() {
        XCTAssertEqual(SpeechRatePreset.all.map(\.label),
                       ["0.8x", "1.0x", "1.25x", "1.5x", "2.0x"])
        XCTAssertEqual(SpeechRatePreset.all.map(\.rate),
                       [-20, 0, 25, 50, 100])
        XCTAssertTrue(SpeechRatePreset.isSelected(rate: 25, preset: 25))
        XCTAssertFalse(SpeechRatePreset.isSelected(rate: 30, preset: 25))
    }

    // MARK: 章节预计时长

    func testChapterReadingEstimate() {
        // 无样本 400 字/分
        XCTAssertEqual(ChapterReadingEstimate.charsPerMinute(
            readCharacters: 0, readingSeconds: 0), 400)
        XCTAssertEqual(ChapterReadingEstimate.minutes(
            characters: 2000, charsPerMinute: 400), 5)
        XCTAssertEqual(ChapterReadingEstimate.minutes(
            characters: 1, charsPerMinute: 400), 1)
        XCTAssertEqual(ChapterReadingEstimate.minutes(
            characters: 0, charsPerMinute: 400), 0)
        // 实际速度：6000 字 / 600 秒 = 600 字/分
        XCTAssertEqual(ChapterReadingEstimate.charsPerMinute(
            readCharacters: 6000, readingSeconds: 600), 600)
        // 极端速度夹 200–800；样本太少不用
        XCTAssertEqual(ChapterReadingEstimate.charsPerMinute(
            readCharacters: 100_000, readingSeconds: 300), 800)
        XCTAssertEqual(ChapterReadingEstimate.charsPerMinute(
            readCharacters: 2000, readingSeconds: 3600), 200)
        XCTAssertEqual(ChapterReadingEstimate.charsPerMinute(
            readCharacters: 500, readingSeconds: 60), 400)
        XCTAssertEqual(ChapterReadingEstimate.text(
            characters: 2000, readCharacters: 0, readingSeconds: 0),
            "本章 2000 字 · 预计约 5 分钟")
        XCTAssertEqual(ChapterReadingEstimate.text(
            characters: 0, readCharacters: 0, readingSeconds: 0),
            "本章 0 字")
    }
}
