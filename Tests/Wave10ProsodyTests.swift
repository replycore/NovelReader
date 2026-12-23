import XCTest
@testable import NovelReader

/// D-45 自然听书韵律（指南 §12 标点/语义用例集）：
/// 播放连续性与自然度需真机试听，不在此宣称验收。
final class Wave10ProsodyTests: XCTestCase {

    private func settings(_ strategy: ProsodyStrategy = .manual,
                          style: ProsodyStyle = .novel,
                          intensity: PauseIntensity = .natural)
        -> ProsodySettings {
        var s = ProsodySettings()
        s.strategy = strategy
        s.style = style
        s.intensity = intensity
        return s
    }

    private func plan(_ paragraphs: [String],
                      _ s: ProsodySettings? = nil) -> [ProsodySegment] {
        ProsodyController.plan(title: nil, paragraphs: paragraphs,
                               settings: s ?? settings(),
                               capabilities: .azure)
    }

    // MARK: 标点识别（指南 §4.2/§12）

    func testEnglishAbbreviationAndDecimalsNotSplit() {
        let segments = plan(["Mr. Smith paid 3.14 dollars on iOS 17.5. He left."])
        XCTAssertEqual(segments.count, 2)
        XCTAssertTrue(segments[0].text.contains("Mr. Smith"))
        XCTAssertTrue(segments[0].text.contains("3.14"))
        XCTAssertTrue(segments[0].text.contains("17.5"))
    }

    func testContinuousPunctuationGrouped() {
        let segments = plan(["真的吗？！他愣住了……然后笑了！！"])
        XCTAssertEqual(segments.map(\.text),
                       ["真的吗？！", "他愣住了……", "然后笑了！！"])
        XCTAssertEqual(segments[1].boundary, .sentence)
        // 省略号档降到指南下限 450，微变不低于下限（D-97）
        XCTAssertTrue((450...800).contains(segments[1].pauseAfterMs))
    }

    func testMixedChineseEnglishAndBrackets() {
        let segments = plan(["他打开 App（版本 2.0），看见了提示。“走吧。”她说。"])
        XCTAssertEqual(segments.count, 3)
        XCTAssertTrue(segments[0].text.contains("（版本 2.0）"))
    }

    func testEndingKindClassification() {
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "他说，"), .comma)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "苹果、"), .enumerationComma)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "其一；"), .semicolon)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "如下："), .colon)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "走吧。”"), .period)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "话音未落……"), .ellipsis)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "他忽然——"), .dash)
        XCTAssertEqual(PunctuationAnalyzer.endingKind(of: "没有标点"), .none)
    }

    // MARK: 语义分段（指南 §5）

    func testGuideExamplePausesDiffer() {
        // 指南 §5 例句：三句停顿不机械一致，逗号处轻停顿
        let segments = plan(["他推开门。房间里空无一人。他突然意识到，事情远没有结束。"])
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments[0].boundary, .sentence)
        XCTAssertTrue((320...450).contains(segments[0].pauseAfterMs))
    }

    func testLongSentenceClauseSplit() {
        let long = "他沿着青石板路慢慢走过长长的巷子，看见两边店铺的灯火一盏接一盏亮起来，又听见远处传来隐约的钟声，心里忽然安定了许多。"
        let segments = plan([long])
        XCTAssertGreaterThan(segments.count, 1)
        XCTAssertEqual(segments.first?.boundary, .clause)
        // 意群段后停顿为逗号档量级，不到句末档
        XCTAssertLessThan(segments.first!.pauseAfterMs, 320)
    }

    func testShortSentencesNotSplit() {
        let segments = plan(["他点头。她笑。走吧。"])
        XCTAssertEqual(segments.count, 3)
    }

    // MARK: 对话（指南 §6）

    func testDialogueTransitions() {
        // 归属+引号同段不拆（§6.5），两轮对话两段
        let segments = plan(["他说：“你准备好了吗？”她回答：“已经准备好了。”他点了点头。"])
        XCTAssertEqual(segments.count, 3)
        XCTAssertTrue(segments[0].isDialogue)
        XCTAssertTrue(segments[1].isDialogue)
        // 人物切换对话档（220 微变 ±8%，D-97 调短）
        XCTAssertEqual(segments[0].boundary, .dialogue)
        XCTAssertTrue((200...240).contains(segments[0].pauseAfterMs))
        XCTAssertEqual(segments[1].boundary, .dialogue)
    }

    func testNestedQuotesNotSplitInside() {
        let segments = plan(["他说：“她刚才喊‘快跑！’然后就没影了。”众人面面相觑。"])
        XCTAssertEqual(segments.count, 2)
        XCTAssertTrue(segments[0].text.contains("‘快跑！’"))
    }

    // MARK: 优先级不叠加（指南 §3.2）

    func testParagraphBoundaryOverridesSentence() {
        let segments = plan(["第一段结束。", "第二段开始。"])
        XCTAssertEqual(segments[0].boundary, .paragraph)
        // 段落档 450 微变，不叠加句末 320（D-97 调短）
        XCTAssertTrue((410...490).contains(segments[0].pauseAfterMs))
    }

    func testSceneAndChapterBoundaries() {
        let segments = plan(["场景一结束。", "***", "场景二开始。"])
        XCTAssertEqual(segments.count, 2) // 场景标记不朗读
        XCTAssertEqual(segments[0].boundary, .scene)
        XCTAssertTrue((640...760).contains(segments[0].pauseAfterMs))
        XCTAssertEqual(segments[1].boundary, .chapter)
        XCTAssertEqual(segments[1].pauseAfterMs, 1000)
    }

    func testRawTextParagraphsAndTitle() {
        let segments = ProsodyController.plan(
            rawText: "第一章 青石镇\n\n他推开门。\n房间里空无一人。\n\n她站在桥上。",
            settings: settings(), capabilities: .azure)
        XCTAssertEqual(segments.first?.boundary, .title)
        // 普通换行不逐行成段：两句同段，句间为句末档
        XCTAssertEqual(segments[1].boundary, .sentence)
        XCTAssertEqual(segments[2].boundary, .paragraph)
    }

    // MARK: 策略（指南 §9）

    func testStrategyDifferences() {
        let paragraphs = ["他推开门。房间里空无一人。", "她站在桥上。"]
        // D-98：Hybrid 同段多句合并一次合成，段落边界才分段
        let hybrid = plan(paragraphs, settings(.hybrid))
        XCTAssertEqual(hybrid.count, 2)
        XCTAssertEqual(hybrid[0].text, "他推开门。房间里空无一人。")
        XCTAssertGreaterThan(hybrid[0].pauseAfterMs, 0) // 段落边界补
        let native = plan(paragraphs, settings(.native))
        XCTAssertEqual(native.count, 2) // Native 同样整段合成
        XCTAssertTrue(native.allSatisfy { $0.pauseAfterMs == 0 })
        let manual = plan(paragraphs, settings(.manual))
        XCTAssertGreaterThan(manual[0].pauseAfterMs, 0)
    }

    // MARK: 合成单元合并（D-98）

    func testHybridMergesClausesAndSentences() {
        // 长句意群 + 后续句同段合并，停顿全 0 也不逐段合成
        var s = settings(.hybrid)
        s.paragraphPause = 0
        s.dialoguePause = 0
        s.chapterPause = 0
        let segments = plan(
            ["他沿着青石板路慢慢走过长长的巷子，看见两边店铺的灯火一盏接一盏亮起来，又听见远处传来隐约的钟声，心里忽然安定了许多。他停下脚步。她也停下。"],
            s)
        XCTAssertEqual(segments.count, 1)
        XCTAssertTrue(segments[0].text.hasSuffix("她也停下。"))
        XCTAssertEqual(segments[0].pauseAfterMs, 0)
    }

    func testHybridDialogueMergeRules() {
        let text = ["他说：“你准备好了吗？”她回答：“已经准备好了。”他点了点头。"]
        // 对话停顿 >0：对话边界保留分段
        XCTAssertEqual(plan(text, settings(.hybrid)).count, 3)
        // 对话停顿 0 且不换声：跨对话合并整段
        var zero = settings(.hybrid)
        zero.dialoguePause = 0
        XCTAssertEqual(plan(text, zero).count, 1)
        // 对话多音色（mergeDialogue=false）：停顿 0 也分段换声
        let voiced = ProsodyController.plan(
            title: nil, paragraphs: text, settings: zero,
            capabilities: .azure, mergeDialogue: false)
        XCTAssertEqual(voiced.count, 3)
    }

    func testMergeCapAndManualUnmerged() {
        let sentence = "他推开门走进院子，看见月亮挂在屋檐上。"
        let long = [String(repeating: sentence, count: 30)]
        let hybrid = plan(long, settings(.hybrid))
        XCTAssertGreaterThan(hybrid.count, 1)
        XCTAssertTrue(hybrid.allSatisfy {
            $0.text.count <= ProsodyController.maxSynthesisUnitChars
        })
        // Manual 逐段停顿不合并
        XCTAssertEqual(plan(["他点头。她笑。走吧。"],
                            settings(.manual)).count, 3)
    }

    func testSSMLSilenceByStrategy() {
        var tts = TTSSettings()
        tts.prosody = settings(.manual)
        let manual = SSMLBuilder.buildSentence("灯还亮着，他说。", settings: tts)
        XCTAssertTrue(manual.contains("Comma-exact\" value=\"140ms\""))
        XCTAssertTrue(manual.contains("Sentenceboundary-exact\" value=\"0ms\""))
        tts.prosody = settings(.hybrid)
        let hybrid = SSMLBuilder.buildSentence("灯还亮着，他说。", settings: tts)
        XCTAssertFalse(hybrid.contains("mstts:silence"))
        tts.prosody.enabled = false
        let legacy = SSMLBuilder.buildSentence("灯还亮着，他说。", settings: tts)
        XCTAssertTrue(legacy.contains("Comma-exact\" value=\"100ms\""))
    }

    // MARK: 预设与强度（指南 §7/§11）

    func testPresets() {
        let paragraphs = ["他推开门。", "她站在桥上。"]
        let fast = plan(paragraphs, settings(.manual, style: .fast))
        let gentle = plan(paragraphs, settings(.manual, style: .gentle))
        XCTAssertLessThan(fast[0].pauseAfterMs, gentle[0].pauseAfterMs)
        // 悬疑：问号收尾悬念留白长于小说档
        let suspense = plan(["门后是谁？他屏住呼吸。"],
                            settings(.manual, style: .suspense))
        let novel = plan(["门后是谁？他屏住呼吸。"], settings(.manual))
        XCTAssertGreaterThan(suspense[0].pauseAfterMs, novel[0].pauseAfterMs)
    }

    func testIntensityCoefficientAndChapterFloor() {
        let paragraphs = ["他推开门。", "她站在桥上。"]
        let compact = plan(paragraphs, settings(.manual, intensity: .compact))
        let slow = plan(paragraphs, settings(.manual, intensity: .slow))
        XCTAssertLessThan(compact[0].pauseAfterMs, slow[0].pauseAfterMs)
        // 章节档不乘系数
        XCTAssertEqual(compact[1].pauseAfterMs, 1000)
        XCTAssertEqual(slow[1].pauseAfterMs, 1000)
    }

    func testVariationDeterministic() {
        let a = plan(["他推开门。房间里空无一人。她站在桥上。"])
        let b = plan(["他推开门。房间里空无一人。她站在桥上。"])
        XCTAssertEqual(a, b)
        // 不同句子同档停顿不完全一致（微变生效）
        let pauses = Set(a.dropLast().map(\.pauseAfterMs))
        XCTAssertGreaterThan(pauses.count, 1)
    }

    // MARK: 设置兼容与缓存键

    func testOldJSONCompatibilityAndReset() throws {
        let old = #"{"region":"eastasia","voice":"zh-CN-XiaoxiaoNeural"}"#
        let decoded = try JSONDecoder().decode(
            TTSSettings.self, from: Data(old.utf8))
        XCTAssertTrue(decoded.prosody.enabled)
        XCTAssertEqual(decoded.prosody.strategy, .hybrid)
        XCTAssertEqual(decoded.prosody.paragraphPause, 450)

        var changed = TTSSettings()
        changed.prosody.style = .fast
        changed.prosody.paragraphPause = 900
        changed.resetToDefaultsKeepingVoice()
        XCTAssertEqual(changed.prosody, ProsodySettings())
    }

    func testCacheKeyIncludesProsody() {
        var a = TTSSettings()
        var b = TTSSettings()
        b.prosody.strategy = .manual
        XCTAssertNotEqual(
            TTSAudioCache.key(text: "灯还亮着。", settings: a,
                              engineFingerprint: "azure:eastasia"),
            TTSAudioCache.key(text: "灯还亮着。", settings: b,
                              engineFingerprint: "azure:eastasia"))
        a.prosody.enabled = false
        XCTAssertNotEqual(a.prosody.fingerprint, b.prosody.fingerprint)
    }

    func testCapabilitiesDeclaration() {
        XCTAssertTrue(TTSProviderCapabilities.azure.supportsSSML)
        XCTAssertFalse(TTSProviderCapabilities.imported.supportsSSML)
        XCTAssertTrue(TTSProviderCapabilities.imported.supportsAudioChunking)
    }

    func testOriginalTextPreserved() {
        // 原文不破坏：段文本拼接保留全部实义字符与标点
        let original = "他说：“走吧！”雾散了……"
        let segments = plan([original])
        XCTAssertEqual(segments.map(\.text).joined(), original)
    }

    // MARK: D-97 停顿调短与防叠加

    func testShortenedDefaults() {
        let d = ProsodySettings()
        XCTAssertEqual(d.paragraphPause, 450)
        XCTAssertEqual(d.dialoguePause, 220)
        XCTAssertEqual(d.chapterPause, 1000)
        let p = ProsodyParameters.preset(.novel)
        XCTAssertEqual(p.comma.base, 140)
        XCTAssertEqual(p.period.base, 320)
        XCTAssertEqual(p.sentenceEnd, 320)
        XCTAssertEqual(p.sceneChange, 700)
        // 预设相对次序保留：快节奏 < 小说 < 舒缓
        XCTAssertLessThan(ProsodyParameters.preset(.fast).paragraphEnd,
                          p.paragraphEnd)
        XCTAssertLessThan(p.paragraphEnd,
                          ProsodyParameters.preset(.gentle).paragraphEnd)
    }

    func testSavedPausesNotOverwritten() throws {
        // 已存滑杆值解码原样保留，新默认只影响缺字段/新装
        let json = #"{"paragraphPause":650,"dialoguePause":300,"chapterPause":1500}"#
        let decoded = try JSONDecoder().decode(
            ProsodySettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.paragraphPause, 650)
        XCTAssertEqual(decoded.dialoguePause, 300)
        XCTAssertEqual(decoded.chapterPause, 1500)
    }

    func testManualAzureClausePauseNotDoubled() {
        // Manual+Azure 逗号段停顿已在 SSML exact 里，
        // 播放器间隔归零防双倍；导入引擎无 SSML 仍由播放器等
        let long = "他沿着青石板路慢慢走过长长的巷子，看见两边店铺的灯火一盏接一盏亮起来，又听见远处传来隐约的钟声，心里忽然安定了许多。"
        let azure = ProsodyController.plan(
            title: nil, paragraphs: [long], settings: settings(),
            capabilities: .azure)
        XCTAssertEqual(azure.first?.boundary, .clause)
        XCTAssertEqual(azure.first?.pauseAfterMs, 0)
        let imported = ProsodyController.plan(
            title: nil, paragraphs: [long], settings: settings(),
            capabilities: .imported)
        XCTAssertGreaterThan(imported.first!.pauseAfterMs, 0)
        XCTAssertLessThan(imported.first!.pauseAfterMs, 200)
    }
}
