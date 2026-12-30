import XCTest
@testable import NovelReader

/// D-150：全屏听书右上角定位当前朗读句；
/// 洞句定案为单独一行省略号「……」，纯标点句
/// 句计划层剔除不请求引擎。
final class Wave109LocateEllipsisTests: XCTestCase {
    func testLocateTargetUsesListeningChapterAndLiveParagraph() {
        // 跨章续播：朗读章与阅读章不同，目标取朗读章
        let target = FullscreenLocatePolicy.target(
            listeningChapter: 679,
            paragraphIndices: [-1, 0, 0, 3, 3, 5],
            sentenceIndex: 4)
        XCTAssertEqual(target?.chapter, 679)
        XCTAssertEqual(target?.paragraph, 3)
        // 标题句段 -1 落章首段
        XCTAssertEqual(FullscreenLocatePolicy.target(
            listeningChapter: 679,
            paragraphIndices: [-1, 0], sentenceIndex: 0)?.paragraph, 0)
        // 句下标越界/无计划：章首段，不乱跳
        XCTAssertEqual(FullscreenLocatePolicy.target(
            listeningChapter: 679,
            paragraphIndices: [], sentenceIndex: 67)?.paragraph, 0)
        // 无朗读章身份：nil，只收起全屏
        XCTAssertNil(FullscreenLocatePolicy.target(
            listeningChapter: nil,
            paragraphIndices: [0], sentenceIndex: 0))
        XCTAssertNil(FullscreenLocatePolicy.target(
            listeningChapter: -1,
            paragraphIndices: [0], sentenceIndex: 0))
    }

    func testResumeEntryPrefersLiveParagraph() {
        let id = UUID()
        let history = [ListeningHistoryEntry(
            bookID: id, bookTitle: "书", chapterIndex: 3,
            chapterTitle: "第三章", sentenceIndex: 1,
            paragraphIndex: 7, sentenceExcerpt: "摘录")]
        // 实时段下标在场不用历史旧锚点
        XCTAssertEqual(HomeListeningBallPolicy.resumeEntry(
            bookID: id, bookTitle: "书", chapterIndex: 3,
            chapterTitle: "第三章", sentenceIndex: 42,
            paragraphIndex: 12, history: history).paragraphIndex, 12)
        // 实时值无效（标题句 -1）回退历史锚点
        XCTAssertEqual(HomeListeningBallPolicy.resumeEntry(
            bookID: id, bookTitle: "书", chapterIndex: 3,
            chapterTitle: "第三章", sentenceIndex: 42,
            paragraphIndex: -1, history: history).paragraphIndex, 7)
    }

    func testSpeakable判定() {
        XCTAssertFalse(SpeakableTextPolicy.isSpeakable("……"))
        XCTAssertFalse(SpeakableTextPolicy.isSpeakable("。"))
        XCTAssertFalse(SpeakableTextPolicy.isSpeakable("***"))
        XCTAssertFalse(SpeakableTextPolicy.isSpeakable("「」"))
        XCTAssertFalse(SpeakableTextPolicy.isSpeakable(""))
        XCTAssertTrue(SpeakableTextPolicy.isSpeakable("嗯。"))
        XCTAssertTrue(SpeakableTextPolicy.isSpeakable("第3章"))
        XCTAssertTrue(SpeakableTextPolicy.isSpeakable("Hello。"))
    }

    func testPlannerDropsEllipsisParagraphBothPaths() {
        let chapter = Chapter(
            index: 678, title: "第六百七十九章 搭档",
            paragraphs: ["她吐出一大口血来。", "……",
                         "敌人对颈圈的作用一清二楚。"],
            inlineImages: [])
        for prosody in [true, false] {
            var settings = TTSSettings()
            settings.prosody.enabled = prosody
            let plan = ChapterSentencePlanner.plan(
                chapter: chapter, settings: settings, rules: [])
            XCTAssertFalse(plan.sentences.contains {
                !SpeakableTextPolicy.isSpeakable($0)
            }, "prosody=\(prosody) 不应有纯标点句")
            XCTAssertTrue(plan.sentences.contains {
                $0.contains("一大口血")
            })
            XCTAssertTrue(plan.sentences.contains {
                $0.contains("一清二楚")
            })
            // 等长不变量
            XCTAssertEqual(plan.dialogueFlags.count,
                           plan.sentences.count)
            XCTAssertEqual(plan.paragraphIndices.count,
                           plan.sentences.count)
            XCTAssertTrue(plan.pauseOverrides.keys.allSatisfy {
                plan.sentences.indices.contains($0)
            })
        }
    }

    func testPlannerMergesEllipsisPauseIntoPrevious() {
        var settings = TTSSettings()
        settings.prosody.enabled = false
        let chapter = Chapter(
            index: 0, title: "第一章",
            paragraphs: ["她站了起来。", "……", "远处有钟声。"],
            inlineImages: [])
        let plan = ChapterSentencePlanner.plan(
            chapter: chapter, settings: settings, rules: [])
        // 省略号段的段落停顿并入前句（取较大）
        let previous = plan.sentences.firstIndex {
            $0.contains("站了起来")
        }
        XCTAssertNotNil(previous)
        XCTAssertEqual(
            plan.pauseOverrides[previous ?? -1],
            settings.pauses.paragraph)
    }
}
