import XCTest
@testable import NovelReader

/// 第十一波 D-49：TXT 章节识别 / 阅读自定义 / 合成增强 /
/// 缓存进度 / 悬浮球逻辑（UI 本体真机验收）。
final class Wave14FocusTests: XCTestCase {

// MARK: TXT 标题分类

func testClassifyChapterVariants() {
for title in ["第一章 桥洞", "第12章", "第一百零三回 风波",
"第3节", "第五话", "第2幕", "Chapter 7 The Bridge",
"chapter 12", "第八章 决战", "《第九章》",
"★第十章★", "001", "12、钟声", "3. 雾桥"] {
XCTAssertEqual(TXTChapterSplitter.classify(title),.chapter, title)
}
}

func testClassifyVolumeAndSpecial() {
for title in ["第一卷 青桥", "第二篇", "卷三", "第4集", "第3部"] {
XCTAssertEqual(TXTChapterSplitter.classify(title),.volume, title)
}
for title in ["序章", "楔子", "引子", "前言", "后记", "尾声",
"番外一 旧事", "大结局", "终章", "外传"] {
XCTAssertEqual(TXTChapterSplitter.classify(title),.special, title)
}
}

func testClassifyBodyNotTitle() {
// 正文行中间含第X章不切；过长行不作标题；句末标点行是正文
XCTAssertEqual(TXTChapterSplitter.classify(
"他想起第一章里写的那座桥，心里一沉。"),.body)
XCTAssertEqual(TXTChapterSplitter.classify(
"第一章" + String(repeating: "长", count: 70)),.body)
XCTAssertEqual(TXTChapterSplitter.classify(
"第一章的内容他都记得很清楚！"),.body)
XCTAssertEqual(TXTChapterSplitter.classify("2024"),.body)
XCTAssertEqual(TXTChapterSplitter.classify("他推开门，房间里空无一人"),.body)
}

func testSplitWithVolumePrefix() {
let text = """
第一卷 青桥
第一章 雾起
雾起青桥。
第二章 钟声
钟声远了。
第二卷 远山
第一章 启程
他出发了。
"""
let chapters = TXTChapterSplitter.split(text)
XCTAssertEqual(chapters.count, 3)
XCTAssertEqual(chapters[0].title, "第一卷 青桥 · 第一章 雾起")
XCTAssertEqual(chapters[2].title, "第二卷 远山 · 第一章 启程")
XCTAssertEqual(chapters[2].paragraphs, ["他出发了。"])
}

func testSplitTOCNotShattered() {
var lines = ["目录"]
for i in 1...8 { lines.append("第\(i)章 标题\(i)")}
lines += ["第一章 标题1", "正文开始，雾起青桥。", "第二章 标题2", "钟声响了。"]
let chapters = TXTChapterSplitter.split(lines.joined(separator: "\n"))
// 目录区不切碎：目录行保留在前言章，真章照常切
XCTAssertEqual(chapters.count, 3)
XCTAssertTrue(chapters[0].paragraphs.contains("第8章 标题8"))
XCTAssertEqual(chapters[1].title, "第一章 标题1")
XCTAssertEqual(chapters[2].paragraphs, ["钟声响了。"])
}

func testSplitNumericOnlyBook() {
let text = "001\n第一段。\n002\n第二段。\n003\n第三段。"
let chapters = TXTChapterSplitter.split(text)
XCTAssertEqual(chapters.count, 3)
XCTAssertEqual(chapters[1].paragraphs, ["第二段。"])
}

func testSplitNumericNoiseWithRealChapters() {
// 真章标题与数字行并存：数字行降正文不双轨切碎
let text = "第一章 雾起\n他数了数。\n12\n又数了一遍。\n第二章 钟声\n钟响了。"
let chapters = TXTChapterSplitter.split(text)
XCTAssertEqual(chapters.count, 2)
XCTAssertTrue(chapters[0].paragraphs.contains("12"))
}

func testSplitNoTitlesFallbackEven() {
let paragraph = String(repeating: "雾桥夜话灯还亮着他推门进去。", count: 40)
let text = Array(repeating: paragraph, count: 40).joined(separator: "\n")
let chapters = TXTChapterSplitter.split(text)
XCTAssertGreaterThan(chapters.count, 2)
XCTAssertEqual(chapters[0].title, "第1部分")
// 段落不丢失
XCTAssertEqual(chapters.reduce(0) { $0 + $1.paragraphs.count}, 40)
// 各章字数大致均匀（最大不超过目标 2 倍）
let sizes = chapters.map { $0.paragraphs.reduce(0) { $0 + $1.count}}
XCTAssertLessThan(sizes.max()!, TXTChapterSplitter.fallbackChapterChars * 2)
}

func testSplitShortNoTitleSingleChapter() {
let chapters = TXTChapterSplitter.split("第一段。\n第二段。")
XCTAssertEqual(chapters.count, 1)
XCTAssertEqual(chapters[0].title, "正文")
}

func testCleanTitleStripsDecoration() {
XCTAssertEqual(TXTChapterSplitter.cleanTitle("★第八章决战★"), "第八章决战")
XCTAssertEqual(TXTChapterSplitter.cleanTitle("★第十章★"), "第十章")
}

// MARK: 阅读自定义新字段兼容

func testReaderSettingsNewFieldsDefaultsAndOldJSON() throws {
let d = ReaderSettings()
XCTAssertEqual(d.leftTapAction,.previousPage)
XCTAssertEqual(d.rightTapAction,.nextPage)
XCTAssertEqual(d.centerTapAction,.toggleBars)
XCTAssertTrue(d.textSelectionEnabled)
let old = try JSONDecoder().decode(
ReaderSettings.self, from: Data("{}".utf8))
XCTAssertEqual(old.headerAlignment,.leading)
XCTAssertEqual(old.footerAlignment,.trailing)
var custom = ReaderSettings()
custom.leftTapAction = .none
custom.progressStyle = .ring
custom.headerContent = .bookAndChapter
let round = try JSONDecoder().decode(
ReaderSettings.self, from: JSONEncoder().encode(custom))
XCTAssertEqual(round, custom)
}

// MARK: Azure style

func testSSMLStyleInjectionAndValidation() {
var settings = TTSSettings()
settings.azureStyle = "cheerful"
settings.azureStyleDegree = 1.5
let ssml = SSMLBuilder.buildSentence("你好。", settings: settings)
XCTAssertTrue(ssml.contains(
"<mstts:express-as style=\"cheerful\" styledegree=\"1.50\">"))
XCTAssertTrue(ssml.contains("</mstts:express-as>"))
// 非法 style 不注入（防 SSML 注入/冒充生效）
settings.azureStyle = "x\"><script>"
let bad = SSMLBuilder.buildSentence("你好。", settings: settings)
XCTAssertFalse(bad.contains("express-as"))
XCTAssertFalse(bad.contains("<script>"))
// 默认无风格不注入
XCTAssertFalse(SSMLBuilder.buildSentence(
"你好。", settings: TTSSettings()).contains("express-as"))
}

func testVoiceStyleListDecode() throws {
let json = """
[{"Name":"Xiaoxiao","ShortName":"zh-CN-XiaoxiaoNeural",
"Gender":"Female","Locale":"zh-CN",
"StyleList":["chat","cheerful","sad"]},
{"Name":"Yunxi","ShortName":"zh-CN-YunxiNeural",
"Gender":"Male","Locale":"zh-CN"}]
"""
let voices = try AzureVoice.parseList(Data(json.utf8))
XCTAssertEqual(voices[0].styleList, ["chat", "cheerful", "sad"])
XCTAssertEqual(voices[1].styleList, [])
XCTAssertEqual(AzureVoice.styleLabel("cheerful"), "愉快（cheerful）")
XCTAssertEqual(AzureVoice.styleLabel("unknown-x"), "unknown-x")
}

func testTTSSettingsStyleOldJSONAndReset() throws {
let old = try JSONDecoder().decode(
TTSSettings.self, from: Data("{}".utf8))
XCTAssertEqual(old.azureStyle, "")
XCTAssertEqual(old.azureStyleDegree, 1)
var s = TTSSettings()
s.azureStyle = "sad"; s.azureStyleDegree = 2
s.resetToDefaultsKeepingVoice()
XCTAssertEqual(s.azureStyle, "")
XCTAssertEqual(s.azureStyleDegree, 1)
// 风格进音频缓存键防串音
var styled = TTSSettings(); styled.azureStyle = "sad"
XCTAssertNotEqual(
TTSAudioCache.key(text: "句。", settings: TTSSettings()),
TTSAudioCache.key(text: "句。", settings: styled))
}

// MARK: 重试退避

func testRetryPolicy() {
XCTAssertTrue(SynthesisRetryPolicy.shouldRetry(attempt: 1, retryable: true))
XCTAssertTrue(SynthesisRetryPolicy.shouldRetry(attempt: 2, retryable: true))
XCTAssertFalse(SynthesisRetryPolicy.shouldRetry(attempt: 3, retryable: true))
XCTAssertFalse(SynthesisRetryPolicy.shouldRetry(attempt: 1, retryable: false))
XCTAssertEqual(SynthesisRetryPolicy.delaySeconds(afterAttempt: 1), 0.5)
XCTAssertEqual(SynthesisRetryPolicy.delaySeconds(afterAttempt: 2), 1.5)
XCTAssertTrue(SynthesisRetryPolicy.isRetryableHTTP(429))
XCTAssertTrue(SynthesisRetryPolicy.isRetryableHTTP(503))
XCTAssertFalse(SynthesisRetryPolicy.isRetryableHTTP(401))
XCTAssertFalse(SynthesisRetryPolicy.isRetryableHTTP(400))
}

func testNRSErrorRetryable() {
XCTAssertTrue(NRSExecuteError.network("超时", step: 1).isRetryable)
XCTAssertTrue(NRSExecuteError.httpStatus(503, step: 1, snippet: "").isRetryable)
XCTAssertFalse(NRSExecuteError.httpStatus(403, step: 1, snippet: "").isRetryable)
XCTAssertFalse(NRSExecuteError.badURL("x", step: 1).isRetryable)
XCTAssertFalse(NRSExecuteError.unsupportedParserRule("r", step: 1).isRetryable)
}

// MARK: 缓存进度

func testCacheProgressCompute() {
// 第十三波 D-52 窗口口径：目标 100、句长 10/20/30/40，
// 规划窗口含当前句累计 10+20+30+40=100 共 4 句
let p = SynthesisCacheProgress.compute(
sentenceLengths: [10, 20, 30, 40], currentIndex: 0,
cachedIndices: [0, 1, 2, 99], targetChars: 100,
synthesizingIndices: [3, 99])
XCTAssertEqual(p.cachedSentences, 3)
XCTAssertEqual(p.plannedSentences, 4)
XCTAssertEqual(p.totalSentences, 4)
XCTAssertEqual(p.cachedAheadChars, 60)
XCTAssertEqual(p.plannedChars, 100)
XCTAssertEqual(p.aheadFraction, 0.6, accuracy: 0.001)
XCTAssertEqual(p.fraction, 0.75, accuracy: 0.001)
XCTAssertEqual(p.synthesizingCount, 1) // 窗口外 99 不计
XCTAssertFalse(p.isWindowFull)
// 关闭提前缓存：窗口只有当前句，未缓存不假满格
let off = SynthesisCacheProgress.compute(
sentenceLengths: [10], currentIndex: 0,
cachedIndices: [], targetChars: 0)
XCTAssertEqual(off.plannedSentences, 1)
XCTAssertEqual(off.aheadFraction, 0)
XCTAssertFalse(off.isWindowFull)
}
}
