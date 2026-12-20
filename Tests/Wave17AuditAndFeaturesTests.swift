import XCTest
@testable import NovelReader

/// 第十三波 D-52：D-51 记账项处置 + 听书历史/章节预加载/
/// 书架批量多选核心逻辑。
final class Wave17AuditAndFeaturesTests: XCTestCase {

    // MARK: 预缓存进度口径

    func testCacheProgressWindowAtChapterEnd() {
        // 章末窗口小于目标：分母是窗口实际字数，能到满格
        let p = SynthesisCacheProgress.compute(
            sentenceLengths: [100, 100, 50], currentIndex: 2,
            cachedIndices: [2], targetChars: 1000)
        XCTAssertEqual(p.plannedSentences, 1)
        XCTAssertEqual(p.plannedChars, 50)
        XCTAssertEqual(p.aheadFraction, 1, accuracy: 0.001)
        XCTAssertTrue(p.isWindowFull)
        // 窗口外旧缓存不计数（跳句遗留）
        let jumped = SynthesisCacheProgress.compute(
            sentenceLengths: [10, 10, 10, 10], currentIndex: 2,
            cachedIndices: [0, 1], targetChars: 10)
        XCTAssertEqual(jumped.cachedSentences, 0)
        XCTAssertEqual(jumped.plannedSentences, 1)
    }

    // MARK: 自定义字体字重提示 / 页脚时钟 / 格式标签

    func testCustomFontWeightNotice() {
        XCTAssertNil(FontWeightNotice.notice(
            customFontName: nil, weight: .bold))
        XCTAssertNil(FontWeightNotice.notice(
            customFontName: "MyFont", weight: .regular))
        let notice = FontWeightNotice.notice(
            customFontName: "MyFont", weight: .bold)
        XCTAssertNotNil(notice)
        XCTAssertTrue(notice?.contains("不生效") == true)
    }

    func testHeaderFooterClockRefreshNeed() {
        XCTAssertTrue(HeaderFooterContent.time.needsClockRefresh)
        XCTAssertTrue(HeaderFooterContent.battery.needsClockRefresh)
        XCTAssertTrue(HeaderFooterContent.timeAndBattery.needsClockRefresh)
        XCTAssertFalse(HeaderFooterContent.bookTitle.needsClockRefresh)
        XCTAssertFalse(HeaderFooterContent.progress.needsClockRefresh)
        XCTAssertFalse(HeaderFooterContent.chapterProgress.needsClockRefresh)
    }

    func testUnverifiedFormatLabels() {
        XCTAssertEqual(BookFormat.settingsLabel(for: "azw3"), "AZW3*")
        XCTAssertEqual(BookFormat.settingsLabel(for: "umd"), "UMD*")
        XCTAssertEqual(BookFormat.settingsLabel(for: "epub"), "EPUB")
        XCTAssertEqual(BookFormat.settingsLabel(for: "mobi"), "MOBI")
    }

    func testFontDownloadTimeoutPolicy() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(FontDownloadManager.isTimedOut(
            startedAt: start,
            now: start.addingTimeInterval(59), state: .downloading))
        XCTAssertTrue(FontDownloadManager.isTimedOut(
            startedAt: start,
            now: start.addingTimeInterval(60), state: .downloading))
        // 已到终态不再判超时
        XCTAssertFalse(FontDownloadManager.isTimedOut(
            startedAt: start,
            now: start.addingTimeInterval(600), state: .failed))
        XCTAssertFalse(FontDownloadManager.isTimedOut(
            startedAt: start,
            now: start.addingTimeInterval(600), state: nil))
    }

    // MARK: 繁体搜索

    func testSearchTraditionalDisplayWithSimplifiedQuery() {
        // 原文简体、显示繁体：输简体与输繁体都命中，
        // 摘录为显示形态、偏移与显示文本对齐
        let chapters = [Chapter(
            index: 0, title: "第一章",
            paragraphs: ["他打开电脑学习中文。"])]
        for query in ["电脑", "電腦"] {
            let hits = BookSearch.search(
                chapters: chapters, query: query, traditional: true)
            XCTAssertEqual(hits.count, 1, "query=\(query)")
            XCTAssertTrue(hits[0].excerpt.contains("電腦"))
            let excerptChars = Array(hits[0].excerpt)
            let matched = String(excerptChars[
                hits[0].matchOffsetInExcerpt
                    ..< hits[0].matchOffsetInExcerpt + hits[0].matchLength])
            XCTAssertEqual(matched, "電腦")
        }
    }

    func testSearchSimplifiedDisplayWithTraditionalQuery() {
        // 显示简体（原文繁体书）：输繁体也命中原文形态
        let chapters = [Chapter(
            index: 0, title: "第一章",
            paragraphs: ["他打開電腦學習中文。"])]
        let hits = BookSearch.search(
            chapters: chapters, query: "電腦", traditional: false)
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits[0].excerpt.contains("電腦"))
        // 变体去重
        XCTAssertEqual(BookSearch.queryVariants("电脑").count, 2)
        XCTAssertEqual(BookSearch.queryVariants("abc"), ["abc"])
        XCTAssertTrue(BookSearch.queryVariants("  ").isEmpty)
    }

    // MARK: 备份孤儿文件

    func testBackupOrphanLogic() {
        // 已有 a/b/c，备份带 a，c 仍被引用 → 只删 b
        XCTAssertEqual(
            BackupLogic.orphanFiles(
                existing: ["a", "b", "c"], staged: ["a"],
                referenced: ["c"]),
            ["b"])
        let fonts = [
            CustomFont(fileName: "keep.ttf", postScriptName: "Keep",
                       displayName: "Keep"),
            CustomFont(fileName: "../evil.ttf", postScriptName: "Evil",
                       displayName: "Evil"),
        ]
        XCTAssertEqual(BackupLogic.referencedFontFiles(
            customFonts: fonts), ["keep.ttf"])
        var resolver = ReaderSettingsResolver()
        resolver.global.backgroundImageName = "bg1.jpg"
        var presetSettings = ReaderSettings()
        presetSettings.backgroundImageName = "bg2.jpg"
        let assets = BackupLogic.referencedAssetFiles(
            resolver: resolver,
            presets: [ReaderPreset(name: "p", settings: presetSettings)])
        XCTAssertEqual(assets, ["bg1.jpg", "bg2.jpg"])
    }

    // MARK: 缓存键收窄

    func testCacheKeyNarrowing() {
        // Hybrid 省略 silence：改停顿档不换键
        var hybrid = TTSSettings()
        let base = TTSAudioCache.key(
            text: "句。", settings: hybrid,
            engineFingerprint: "azure:eastasia")
        hybrid.pauses.comma = 999
        hybrid.pauses.sentence = 999
        XCTAssertEqual(base, TTSAudioCache.key(
            text: "句。", settings: hybrid,
            engineFingerprint: "azure:eastasia"))
        // Manual silence 进键：换策略换键
        hybrid.prosody.strategy = .manual
        XCTAssertNotEqual(base, TTSAudioCache.key(
            text: "句。", settings: hybrid,
            engineFingerprint: "azure:eastasia"))
        // 语速 SSML 整数百分比口径：10.1 与 10.4 同键、11 不同
        var rateA = TTSSettings(); rateA.rate = 10.1
        var rateB = TTSSettings(); rateB.rate = 10.4
        var rateC = TTSSettings(); rateC.rate = 11
        XCTAssertEqual(
            TTSAudioCache.key(text: "句。", settings: rateA,
                              engineFingerprint: "azure:eastasia"),
            TTSAudioCache.key(text: "句。", settings: rateB,
                              engineFingerprint: "azure:eastasia"))
        XCTAssertNotEqual(
            TTSAudioCache.key(text: "句。", settings: rateA,
                              engineFingerprint: "azure:eastasia"),
            TTSAudioCache.key(text: "句。", settings: rateC,
                              engineFingerprint: "azure:eastasia"))
        // 非法风格不注入 SSML、也不进键；合法风格进键
        var styled = TTSSettings()
        styled.azureStyle = "bad style!"
        XCTAssertEqual(
            TTSAudioCache.key(text: "句。", settings: TTSSettings(),
                              engineFingerprint: "azure:eastasia"),
            TTSAudioCache.key(text: "句。", settings: styled,
                              engineFingerprint: "azure:eastasia"))
        styled.azureStyle = "cheerful"
        XCTAssertNotEqual(
            TTSAudioCache.key(text: "句。", settings: TTSSettings(),
                              engineFingerprint: "azure:eastasia"),
            TTSAudioCache.key(text: "句。", settings: styled,
                              engineFingerprint: "azure:eastasia"))
        // .nrs 不吃 Azure 参数：改音色/语速/停顿同键，换配置换键
        var nrs = TTSSettings(); nrs.engine = .nrs
        let nrsBase = TTSAudioCache.key(
            text: "句。", settings: nrs, engineFingerprint: "nrs:a")
        nrs.voice = "other"; nrs.rate = 50; nrs.pauses.comma = 999
        XCTAssertEqual(nrsBase, TTSAudioCache.key(
            text: "句。", settings: nrs, engineFingerprint: "nrs:a"))
        XCTAssertNotEqual(nrsBase, TTSAudioCache.key(
            text: "句。", settings: nrs, engineFingerprint: "nrs:b"))
    }

    func testNRSFingerprintIgnoresNameAndID() throws {
        let json = #"""
        {"_ClassName":"JxdAdvCustomTTS","_TTSConfigID":"cfg1",
         "_TTSName":"甲","httpConfigs":{"headers":{}},
         "ttsHandles":[{"forGetMethod":1,
           "url":"https://example.com/tts",
           "params":{"text":"%@"},
           "parser":{"playData":"ResponseData"},
           "httpConfigs":{"headers":{}}}]}
        """#
        let a = try NRSConfigParser.parse(data: Data(json.utf8))[0]
        var renamed = a
        renamed.id = "cfg2"
        renamed.name = "乙"
        renamed.sourceFileName = "other.nrs"
        XCTAssertEqual(a.fingerprint, renamed.fingerprint)
        var changed = a
        changed.handles[0].url = "https://example.com/other"
        XCTAssertNotEqual(a.fingerprint, changed.fingerprint)
    }

    // MARK: 磁盘缓存容量上限

    func testCacheCapacityEvictionLRU() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let files = [
            TTSAudioCache.CacheFileInfo(
                name: "old.mp3", bytes: 600, lastAccess: t0),
            TTSAudioCache.CacheFileInfo(
                name: "mid.mp3", bytes: 600,
                lastAccess: t0.addingTimeInterval(100)),
            TTSAudioCache.CacheFileInfo(
                name: "new.mp3", bytes: 600,
                lastAccess: t0.addingTimeInterval(200)),
        ]
        // 上限 1000：淘汰最旧两份到 600
        XCTAssertEqual(
            TTSAudioCache.evictionVictims(files: files, maxBytes: 1000),
            ["old.mp3", "mid.mp3"])
        // 未超限/不限不淘汰
        XCTAssertTrue(TTSAudioCache.evictionVictims(
            files: files, maxBytes: 1800).isEmpty)
        XCTAssertTrue(TTSAudioCache.evictionVictims(
            files: files, maxBytes: 0).isEmpty)
        // 单文件超上限也会被淘汰（硬上限）
        XCTAssertEqual(
            TTSAudioCache.evictionVictims(files: files, maxBytes: 100),
            ["old.mp3", "mid.mp3", "new.mp3"])
    }

    func testAudioCacheMaxMBDefaultAndCompat() throws {
        XCTAssertEqual(TTSSettings().audioCacheMaxMB, 200)
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data(#"{"voice":"v"}"#.utf8))
        XCTAssertEqual(old.audioCacheMaxMB, 200)
        let over = try JSONDecoder().decode(
            TTSSettings.self,
            from: Data(#"{"audioCacheMaxMB":99999}"#.utf8))
        XCTAssertEqual(over.audioCacheMaxMB, 2048)
        var settings = TTSSettings()
        settings.audioCacheMaxMB = 0
        settings.resetToDefaultsKeepingVoice()
        XCTAssertEqual(settings.audioCacheMaxMB, 200)
    }

    // MARK: 封面尺寸

    func testCoverImageSizing() {
        XCTAssertEqual(
            CoverImageSizing.targetSize(
                original: CGSize(width: 4000, height: 3000)),
            CGSize(width: 600, height: 450))
        // 小图不放大
        XCTAssertEqual(
            CoverImageSizing.targetSize(
                original: CGSize(width: 300, height: 400)),
            CGSize(width: 300, height: 400))
        XCTAssertEqual(
            CoverImageSizing.targetSize(
                original: CGSize(width: 3000, height: 4000),
                maxDimension: CoverImageSizing.backgroundMaxDimension),
            CGSize(width: 1200, height: 1600))
    }

    // MARK: 听书历史

    func testListeningHistoryUpsertDedupAndCap() {
        let bookA = UUID(), bookB = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ id: UUID, chapter: Int, sentence: Int,
                   at offset: TimeInterval) -> ListeningHistoryEntry {
            ListeningHistoryEntry(
                bookID: id, bookTitle: "书", chapterIndex: chapter,
                chapterTitle: "章", sentenceIndex: sentence,
                updatedAt: t0.addingTimeInterval(offset))
        }
        var entries = ListeningHistoryLogic.upsert(
            entry(bookA, chapter: 1, sentence: 3, at: 0), into: [])
        entries = ListeningHistoryLogic.upsert(
            entry(bookB, chapter: 0, sentence: 0, at: 10), into: entries)
        // 同书新位置替换旧条并排到最前
        entries = ListeningHistoryLogic.upsert(
            entry(bookA, chapter: 2, sentence: 7, at: 20), into: entries)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].bookID, bookA)
        XCTAssertEqual(entries[0].chapterIndex, 2)
        XCTAssertEqual(entries[0].sentenceIndex, 7)
        // 上限裁最旧
        let capped = ListeningHistoryLogic.upsert(
            entry(UUID(), chapter: 0, sentence: 0, at: 30),
            into: entries, limit: 2)
        XCTAssertEqual(capped.count, 2)
        XCTAssertEqual(capped[1].bookID, bookA)
        // 删书清理
        XCTAssertEqual(
            ListeningHistoryLogic.removing(
                bookIDs: [bookA], from: entries).map(\.bookID),
            [bookB])
        XCTAssertEqual(
            ListeningHistoryLogic.pruning(
                entries, keepingBookIDs: [bookB]).map(\.bookID),
            [bookB])
    }

    func testListeningHistoryOldJSONCompat() throws {
        // 旧 settings 无字段由调用方取空；单条缺字段容错
        let entry = try JSONDecoder().decode(
            ListeningHistoryEntry.self,
            from: Data(#"{"bookTitle":"雾桥","sentenceIndex":5}"#.utf8))
        XCTAssertEqual(entry.bookTitle, "雾桥")
        XCTAssertEqual(entry.sentenceIndex, 5)
        XCTAssertEqual(entry.chapterIndex, 0)
        // 备份清单旧 JSON 无 listeningHistory 为 nil
        let manifest = try JSONDecoder().decode(
            BackupManifest.self, from: Data(#"{"version":1}"#.utf8))
        XCTAssertNil(manifest.listeningHistory)
    }

    // MARK: 章节预加载

    func testChapterPreloadPolicy() {
        // 接近章末（距末 <=4 段）触发下一章
        XCTAssertTrue(ChapterPreloadPolicy.shouldPreloadNext(
            anchorParagraph: 96, paragraphCount: 100))
        XCTAssertFalse(ChapterPreloadPolicy.shouldPreloadNext(
            anchorParagraph: 50, paragraphCount: 100))
        // 朗读句进度 >=80% 也触发（阅读锚点不在章末）
        XCTAssertTrue(ChapterPreloadPolicy.shouldPreloadNext(
            anchorParagraph: 0, paragraphCount: 100,
            sentenceIndex: 79, sentenceCount: 100))
        XCTAssertFalse(ChapterPreloadPolicy.shouldPreloadNext(
            anchorParagraph: 0, paragraphCount: 100,
            sentenceIndex: 10, sentenceCount: 100))
        XCTAssertTrue(ChapterPreloadPolicy.shouldPreloadPrevious(
            anchorParagraph: 0))
        XCTAssertFalse(ChapterPreloadPolicy.shouldPreloadPrevious(
            anchorParagraph: 20))
        // 保留集合有界：当前+相邻，边界夹取
        XCTAssertEqual(ChapterPreloadPolicy.retainedIndices(
            current: 5, chapterCount: 10), [4, 5, 6])
        XCTAssertEqual(ChapterPreloadPolicy.retainedIndices(
            current: 0, chapterCount: 10), [0, 1])
        XCTAssertEqual(ChapterPreloadPolicy.retainedIndices(
            current: 9, chapterCount: 10), [8, 9])
    }

    func testChapterSentencePlannerAndTrimming() {
        let chapter = Chapter(
            index: 1, title: "第二章",
            paragraphs: ["桥洞里的灯还亮着。她站在雾里。", "远处有钟声。"],
            inlineImages: [InlineImage(paragraphIndex: 0,
                                       fileName: "a.jpg")])
        var settings = TTSSettings()
        settings.prosody.enabled = false
        let plan = ChapterSentencePlanner.plan(
            chapter: chapter, settings: settings, rules: [])
        XCTAssertEqual(plan.chapterIndex, 1)
        XCTAssertTrue(plan.sentences.contains("桥洞里的灯还亮着。"))
        XCTAssertEqual(plan.inlineImageFileNames, ["a.jpg"])
        XCTAssertGreaterThan(plan.characterCount, 0)
        // 指纹：改过滤规则即变（预加载计划不误消费）
        let rules = [FilterRule(keyword: "钟声", action: .delete)]
        XCTAssertNotEqual(
            plan.fingerprint,
            ChapterSentencePlanner.fingerprint(
                chapter: chapter, settings: settings, rules: rules))
        // 裁剪只留相邻章
        let plans = [0: plan, 1: plan, 2: plan, 5: plan]
        let trimmed = ChapterPreloadPolicy.trimming(
            plans, current: 1, chapterCount: 10)
        XCTAssertEqual(Set(trimmed.keys), [0, 1, 2])
    }

    // MARK: 书架批量多选

    func testShelfSelectionLogic() {
        let a = UUID(), b = UUID(), c = UUID()
        var selected = ShelfSelectionLogic.toggling(a, in: [])
        selected = ShelfSelectionLogic.toggling(b, in: selected)
        XCTAssertEqual(selected, [a, b])
        selected = ShelfSelectionLogic.toggling(a, in: selected)
        XCTAssertEqual(selected, [b])
        // 筛选后不可见已选被剔除
        XCTAssertEqual(
            ShelfSelectionLogic.pruning([a, b, c], visibleBookIDs: [b, c]),
            [b, c])
        XCTAssertTrue(ShelfSelectionLogic.isAllVisibleSelected(
            selected: [a, b], visibleBookIDs: [a, b]))
        XCTAssertFalse(ShelfSelectionLogic.isAllVisibleSelected(
            selected: [a], visibleBookIDs: [a, b]))
        XCTAssertFalse(ShelfSelectionLogic.isAllVisibleSelected(
            selected: [], visibleBookIDs: []))
    }
}
