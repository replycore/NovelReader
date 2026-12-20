import XCTest
@testable import NovelReader

/// 第六波：自定义设置兼容/预设/hex/每书隔离 + Azure 音色 + 过滤分组
final class Wave6CustomizationTests: XCTestCase {

    // 旧版 ReaderSettings JSON（只有第一波字段）必须能解码且值保留
    func testOldReaderSettingsJSONDecodes() throws {
        let json = """
        {"font":"楷体","fontSize":21,"lineSpacing":9,"paragraphSpacing":16,
         "margin":30,"themeName":"护眼绿","traditional":true,
         "autoScroll":true,"autoScrollSpeed":45}
        """
        let settings = try JSONDecoder().decode(ReaderSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.font, .kai)
        XCTAssertEqual(settings.fontSize, 21)
        XCTAssertEqual(settings.horizontalMargin, 30) // 旧 margin 跟随
        XCTAssertEqual(settings.themeName, "护眼绿")
        XCTAssertTrue(settings.traditional)
        // 新字段回退默认
        XCTAssertEqual(settings.fontWeight, .regular)
        XCTAssertEqual(settings.brightness, 1)
        XCTAssertEqual(settings.pageTurnMode, .tapStep)
        XCTAssertNil(settings.customFontName)
        XCTAssertNil(settings.backgroundImageName)
    }

    func testReaderSettingsRoundtrip() throws {
        var settings = ReaderSettings()
        settings.fontWeight = .bold
        settings.letterSpacing = 1.5
        settings.firstLineIndent = 2
        settings.alignment = .justified
        settings.useCustomColors = true
        settings.customBackgroundHex = "#112233"
        settings.nightMode = true
        settings.preNightThemeName = "米黄"
        settings.headerContent = .battery
        settings.pageTurnMode = .swipeChapter
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }

    // 旧版 TTSSettings JSON（无 customVoiceName）兼容，旧 voice id 有效
    func testOldTTSSettingsJSONDecodes() throws {
        let json = """
        {"region":"southeastasia","voice":"zh-CN-YunxiNeural","rate":10,"pitch":-5,
         "pauses":{"comma":200,"semicolon":300,"sentence":500,"ellipsis":600,
                   "paragraph":1000,"title":800},
         "backgroundPlayback":true,"sleepMinutes":30}
        """
        let settings = try JSONDecoder().decode(TTSSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.effectiveVoice, "zh-CN-YunxiNeural")
        // 已保存的旧停顿值不被新默认值覆盖（默认减半只影响新装）
        XCTAssertEqual(settings.pauses.comma, 200)
        XCTAssertEqual(PauseSettings().comma, 100)
        XCTAssertEqual(PauseSettings().paragraph, 500)
        var custom = settings
        custom.customVoiceName = " zh-CN-Xiaoxiao:DragonHDLatestNeural "
        XCTAssertEqual(custom.effectiveVoice, "zh-CN-Xiaoxiao:DragonHDLatestNeural")
    }

    func testPresetRoundtripAndBuiltins() throws {
        XCTAssertEqual(ReaderPreset.builtins.map(\.name), ["护眼", "夜间", "大字"])
        let preset = ReaderPreset(name: "我的", settings: ReaderSettings())
        let data = try JSONEncoder().encode([preset])
        let decoded = try JSONDecoder().decode([ReaderPreset].self, from: data)
        XCTAssertEqual(decoded, [preset])
    }

    func testHexColorRoundtrip() {
        let rgb = HexColor.parse("#F5EED8")
        XCTAssertNotNil(rgb)
        XCTAssertEqual(HexColor.format(r: rgb!.r, g: rgb!.g, b: rgb!.b), "#F5EED8")
        XCTAssertEqual(HexColor.format(r: 0, g: 0, b: 0), "#000000")
        XCTAssertEqual(HexColor.format(r: 1, g: 1, b: 1), "#FFFFFF")
        XCTAssertNil(HexColor.parse("not-a-color"))
        XCTAssertNil(HexColor.parse("#12345"))
        XCTAssertNotNil(HexColor.parse("112233"))
    }

    func testPerBookSettingsIsolation() {
        var resolver = ReaderSettingsResolver()
        let bookA = UUID(), bookB = UUID()
        resolver.global.fontSize = 19
        // 未开启时两本都用全局
        XCTAssertEqual(resolver.effective(bookID: bookA).fontSize, 19)
        resolver.setEnabled(true, bookID: bookA)
        var ownA = resolver.effective(bookID: bookA)
        ownA.fontSize = 26
        resolver.set(ownA, bookID: bookA)
        // A 独立、B 与全局不受影响
        XCTAssertEqual(resolver.effective(bookID: bookA).fontSize, 26)
        XCTAssertEqual(resolver.effective(bookID: bookB).fontSize, 19)
        XCTAssertEqual(resolver.global.fontSize, 19)
        // 关掉回全局，再开恢复独立值
        resolver.setEnabled(false, bookID: bookA)
        XCTAssertEqual(resolver.effective(bookID: bookA).fontSize, 19)
        resolver.setEnabled(true, bookID: bookA)
        XCTAssertEqual(resolver.effective(bookID: bookA).fontSize, 26)
        // 改全局不串到独立书
        var global = resolver.global
        global.fontSize = 17
        resolver.set(global, bookID: nil)
        XCTAssertEqual(resolver.effective(bookID: bookA).fontSize, 26)
        XCTAssertEqual(resolver.effective(bookID: bookB).fontSize, 17)
    }

    // MARK: Azure 音色

    func testBuiltinVoicesFormatAndCount() {
        XCTAssertEqual(AzureVoice.builtin.count, 30)
        let ids = AzureVoice.builtin.map(\.shortName)
        XCTAssertEqual(Set(ids).count, ids.count) // 无重复
        for voice in AzureVoice.builtin {
            XCTAssertTrue(voice.shortName.hasPrefix("zh-"), voice.shortName)
            XCTAssertTrue(voice.shortName.hasSuffix("Neural"), voice.shortName)
            XCTAssertTrue(["Female", "Male"].contains(voice.gender), voice.shortName)
            XCTAssertFalse(voice.name.isEmpty)
        }
        // 旧四音色仍在表内
        for old in ["zh-CN-XiaoxiaoNeural", "zh-CN-YunxiNeural",
                    "zh-CN-XiaoyiNeural", "zh-CN-YunjianNeural"] {
            XCTAssertTrue(ids.contains(old), old)
        }
    }

    func testVoicesListJSONParsing() throws {
        let json = """
        [{"Name":"Microsoft Server Speech Text to Speech Voice (zh-CN, XiaoxiaoNeural)",
          "DisplayName":"Xiaoxiao","LocalName":"晓晓","ShortName":"zh-CN-XiaoxiaoNeural",
          "Gender":"Female","Locale":"zh-CN","LocaleName":"Chinese (Mandarin, Simplified)",
          "VoiceType":"Neural","Status":"GA"},
         {"Name":"Microsoft Server Speech Text to Speech Voice (zh-HK, WanLungNeural)",
          "DisplayName":"WanLung","LocalName":"雲龍","ShortName":"zh-HK-WanLungNeural",
          "Gender":"Male","Locale":"zh-HK","LocaleName":"Chinese (Cantonese, Traditional)",
          "VoiceType":"Neural","Status":"GA"}]
        """
        let voices = try AzureVoice.parseList(Data(json.utf8))
        XCTAssertEqual(voices.count, 2)
        XCTAssertEqual(voices[0].name, "晓晓")
        XCTAssertEqual(voices[0].shortName, "zh-CN-XiaoxiaoNeural")
        XCTAssertEqual(voices[1].genderLabel, "男")
        // 缓存往返（encode 后 parseList 兼容）
        let data = try JSONEncoder().encode(voices)
        XCTAssertEqual(try AzureVoice.parseList(data), voices)
    }

    func testVoiceFilter() {
        let all = AzureVoice.builtin
        XCTAssertEqual(AzureVoice.filter(all, query: "", locale: "zh-HK", gender: nil).count, 3)
        XCTAssertEqual(AzureVoice.filter(all, query: "", locale: "zh-TW", gender: "Female").count, 2)
        XCTAssertEqual(AzureVoice.filter(all, query: "晓晓", locale: nil, gender: nil).count, 1)
        // "yunxi" 子串同时命中 Yunxi 与 Yunxia，用完整短名区分
        XCTAssertEqual(AzureVoice.filter(all, query: "yunxi", locale: nil, gender: nil).count, 2)
        XCTAssertEqual(AzureVoice.filter(all, query: "YunxiNeural", locale: nil, gender: nil)
            .map(\.shortName), ["zh-CN-YunxiNeural"])
        XCTAssertTrue(AzureVoice.filter(all, query: "不存在", locale: nil, gender: nil).isEmpty)
    }

    // MARK: 过滤分组

    func testFilterGroupingOrderAndCounts() {
        let rules = [
            FilterRule(keyword: "甲", action: .pronounce, replacement: "乙"),
            FilterRule(keyword: "本章完", action: .delete),
            FilterRule(keyword: "求票", action: .skipSentence, enabled: false),
            FilterRule(keyword: "淼", action: .replace, replacement: "水"),
            FilterRule(keyword: "广告", action: .delete),
        ]
        let groups = FilterGrouping.groups(rules: rules)
        XCTAssertEqual(groups.map(\.action), [.delete, .replace, .skipSentence, .pronounce])
        XCTAssertEqual(groups[0].rules.count, 2)
        XCTAssertEqual(groups[0].title, "删除（2/2）")
        XCTAssertEqual(groups[2].title, "跳过整句（0/1）")
        // 空组也保留（空态文案 + 内联添加行）
        let empty = FilterGrouping.groups(rules: [])
        XCTAssertEqual(empty.count, 4)
        XCTAssertTrue(empty.allSatisfy { $0.rules.isEmpty })
    }

    func testFilterHitGrouping() {
        let hits = [
            FilterHit(id: UUID(), keyword: "淼", action: .replace, count: 2),
            FilterHit(id: UUID(), keyword: "本章完", action: .delete, count: 1),
        ]
        let groups = FilterGrouping.hitGroups(hits: hits)
        XCTAssertEqual(groups.map(\.action), [.delete, .replace])
        XCTAssertEqual(groups[1].hits.first?.count, 2)
    }

    // MARK: 提前缓存字符（第六波追加）

    func testPreCachePlanner() {
        let lengths = [100, 200, 300, 400, 500]
        // 目标 1000：100+200+300+400=1000 整句累计达到，缓存到第 4 句
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: 0, targetChars: 1000), 4)
        // 目标 350：100+200=300 不够，再加 300 超过也整句包含
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: 0, targetChars: 350), 3)
        // 从中间句起算
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: 2, targetChars: 700), 4)
        // 目标大于剩余：到末尾
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: 3, targetChars: 10000), 5)
        // 0 = 关闭：只含当前句
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: 2, targetChars: 0), 3)
        // 边界：空数组/越界下标
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: [], currentIndex: 0, targetChars: 1000), 0)
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: 99, targetChars: 1000), 5)
        XCTAssertEqual(PreCachePlanner.cacheEndIndex(
            sentenceLengths: lengths, currentIndex: -3, targetChars: 100), 1)
    }

    func testPreCacheAndAudioCacheDaysDefaultsAndCompat() throws {
        XCTAssertEqual(TTSSettings().preCacheChars, 1000)
        XCTAssertEqual(TTSSettings().audioCacheDays, 7)
        // 旧 JSON 无两字段：回退默认
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data(#"{"voice":"zh-CN-YunxiNeural"}"#.utf8))
        XCTAssertEqual(old.preCacheChars, 1000)
        XCTAssertEqual(old.audioCacheDays, 7)
        // 越界值夹回范围
        let over = try JSONDecoder().decode(
            TTSSettings.self,
            from: Data(#"{"preCacheChars":99999,"audioCacheDays":365}"#.utf8))
        XCTAssertEqual(over.preCacheChars, 10000)
        XCTAssertEqual(over.audioCacheDays, 90)
        var settings = TTSSettings()
        settings.preCacheChars = 0
        settings.audioCacheDays = 0
        let decoded = try JSONDecoder().decode(
            TTSSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }

    // MARK: 已播音频缓存键与过期（第六波追加）

    func testAudioCacheKeySensitivity() {
        // 第十三波 D-52 键收窄：只含真正进单句音频的字段
        var settings = TTSSettings()
        settings.prosody.enabled = false // silence 取停顿档
        let base = TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: settings,
            engineFingerprint: "azure:eastasia")
        XCTAssertEqual(base.count, 64) // SHA256 hex
        XCTAssertEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: settings,
            engineFingerprint: "azure:eastasia"))
        // 文本/音色/语速/音调/有效 silence 变化都换键
        XCTAssertNotEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着", settings: settings,
            engineFingerprint: "azure:eastasia"))
        var changed = settings
        changed.voice = "zh-CN-YunxiNeural"
        XCTAssertNotEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: changed,
            engineFingerprint: "azure:eastasia"))
        changed = settings; changed.rate = 10
        XCTAssertNotEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: changed,
            engineFingerprint: "azure:eastasia"))
        changed = settings; changed.pitch = -5
        XCTAssertNotEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: changed,
            engineFingerprint: "azure:eastasia"))
        changed = settings; changed.pauses.sentence = 500
        XCTAssertNotEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: changed,
            engineFingerprint: "azure:eastasia"))
        // 播放器侧参数不进键：段落/标题停顿、韵律间隔
        changed = settings
        changed.pauses.paragraph = 999
        changed.pauses.title = 999
        changed.prosody.paragraphPause = 999
        changed.prosody.dialoguePause = 999
        changed.prosody.chapterPause = 999
        XCTAssertEqual(base, TTSAudioCache.key(
            text: "桥洞里的灯还亮着。", settings: changed,
            engineFingerprint: "azure:eastasia"))
    }

    func testAudioCacheExpiryBoundary() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        XCTAssertFalse(TTSAudioCache.isExpired(
            lastAccess: now.addingTimeInterval(-7 * day), now: now, days: 7))
        XCTAssertTrue(TTSAudioCache.isExpired(
            lastAccess: now.addingTimeInterval(-7 * day - 1), now: now, days: 7))
        XCTAssertFalse(TTSAudioCache.isExpired(
            lastAccess: now, now: now, days: 1))
        // 0 = 不保留：全部过期
        XCTAssertTrue(TTSAudioCache.isExpired(lastAccess: now, now: now, days: 0))
    }

    // MARK: 翻页动画设置兼容（第六波追加）

    func testPageAnimationDefaultAndCompat() throws {
        XCTAssertEqual(ReaderSettings().pageAnimation, .cover)
        let old = try JSONDecoder().decode(
            ReaderSettings.self, from: Data(#"{"fontSize":20}"#.utf8))
        XCTAssertEqual(old.pageAnimation, .cover)
        var settings = ReaderSettings()
        settings.pageAnimation = .curl
        let decoded = try JSONDecoder().decode(
            ReaderSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.pageAnimation, .curl)
        XCTAssertEqual(PageAnimation.allCases.map(\.rawValue),
                       ["无", "覆盖滑动", "淡入淡出", "仿真卷曲"])
    }
}
