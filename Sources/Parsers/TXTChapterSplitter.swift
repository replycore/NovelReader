import Foundation

/// TXT 章节识别（第十一波 D-49）：行级分类 + 目录页抑制 +
/// 卷分级 + 无标题均匀分章兜底。纯逻辑可单测。
/// 防误判原则：标题必须整行命中且短；正文行中间出现「第X章」
/// 不切；连续多行标题无正文视为目录页不切碎（目录行保留为
/// 一章「目录」正文，后文真标题照常切）。
enum TXTChapterSplitter {
enum LineKind: Equatable {
case volume // 卷/篇/集级（分级：标题带卷名前缀）
case chapter
case special // 序章/楔子/番外等
case body
}

struct ClassifiedLine: Equatable {
var text: String
var kind: LineKind
}

/// 标题行最大字数：超过一律正文（防长行误判）
static let maxTitleLength = 60
/// 目录页判定：连续标题行达到此数且其间无正文
static let tocRunThreshold = 4
/// 无标题兜底：每章目标字数
static let fallbackChapterChars = 6000

private static let numerals = "0-9０-９零〇一二三四五六七八九十百千两万亿"
/// 装饰符包裹：[]《》〈〉「」『』()（）*★☆◆◇■□·—-=~# 等
private static let decoEnd = "[\\]】》〉」』）)\\*★☆◆◇■□·\\-—=~#\\s]*"
private static let deco = "[\\[【《〈「『（(\\*★☆◆◇■□·\\-—=~#\\s]*"

private static func regex(_ pattern: String) -> NSRegularExpression? {
try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
}

/// 卷级：第X卷/篇/集/部 + 可选副题；或「卷X」
private static var volumeRegex: NSRegularExpression? {
regex("^\(deco)(第[\(numerals)]+[卷篇集部]|卷[\(numerals)]+)"
+ "([\\s:：、.．\\-—·]*[^。！？!?；;]{0,40})?\(decoEnd)$")
}
/// 章级：第X章/节/回/话/幕 + 可选副题（副题不含句末标点防正文行）
private static var chapterRegex: NSRegularExpression? {
regex("^\(deco)(第[\(numerals)]+[章节回话幕])"
+ "([\\s:：、.．\\-—·]*[^。！？!?；;]{0,44})?\(decoEnd)$")
}
/// 英文 Chapter/Part/Book N + 可选副题
private static var englishRegex: NSRegularExpression? {
regex("^\(deco)(chapter|part|book)\\s+\\d+"
+ "([\\s:：.\\-—]*[^。！？!?；;]{0,44})?\(decoEnd)$")
}
/// 特殊章：序章/楔子/引子/前言/序言/后记/番外/尾声/大结局/终章等
private static var specialRegex: NSRegularExpression? {
regex("^\(deco)(序章|序言|楔子|引子|前言|引言|后记|尾声|"
+ "大结局|终章|完本感言|上架感言|番外篇?|外传|间章|插曲|目录|目錄)"
+ "([\\s:：、.．\\-—·]*[^。！？!?；;]{0,40})?\(decoEnd)$")
}
/// 纯数字标题行：如「001」「12、」「3. 标题」——纯数字或
/// 数字+短副题；要求副题不含句末标点且整行短
private static var numericRegex: NSRegularExpression? {
regex("^\(deco)(\\d{1,4})([、.．:：\\s]+[^。！？!?；;]{1,30})?\(decoEnd)$")
}

/// 单行分类（不含目录页上下文抑制）。trim 后判定。
static func classify(_ rawLine: String) -> LineKind {
let line = rawLine.trimmingCharacters(in: .whitespaces)
guard !line.isEmpty, line.count <= maxTitleLength else { return.body}
// 含句末标点的行基本是正文（标题副题已在正则里排除，
// 这里再挡装饰符包裹的正文句）
func matches(_ r: NSRegularExpression?) -> Bool {
r?.firstMatch(in: line,
range: NSRange(line.startIndex..., in: line)) != nil
}
if matches(volumeRegex) { return.volume}
if matches(chapterRegex) || matches(englishRegex) { return.chapter}
if matches(specialRegex) { return.special}
if matches(numericRegex) {
// 纯数字行误判风险高：单独数字或数字+副题都要求
// 不像年份/数量——4 位且 >1900 的纯数字多半是年份正文
let digits = line.filter(\.isNumber)
if line.allSatisfy({ $0.isNumber || $0 == " "}),
let value = Int(digits), value > 1900, digits.count == 4 {
return.body
}
return.chapter
}
return.body
}

/// 全文切章。返回章节（index 已重排）。
static func split(_ text: String) -> [Chapter] {
let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
.replacingOccurrences(of: "\r", with: "\n")
let rawLines = normalized.components(separatedBy: "\n")
.map { $0.trimmingCharacters(in: .whitespaces)}
let lines = rawLines.filter {!$0.isEmpty}
guard !lines.isEmpty else { return []}

var kinds = lines.map(classify)
suppressTOC(lines: lines, kinds: &kinds)
suppressNumericNoise(lines: lines, kinds: &kinds)

let hasTitle = kinds.contains { $0 != .body}
guard hasTitle else { return fallbackSplit(lines)}

var chapters: [Chapter] = []
var currentVolume: String?
var title = "正文"
var paragraphs: [String] = []
var sawTitle = false

func flush() {
let body = paragraphs.filter {!$0.isEmpty}
guard !body.isEmpty || sawTitle else { return}
// 卷标题章本身无正文时不单独成章（卷名进后续章标题前缀）
if body.isEmpty, chapters.isEmpty || title == currentVolume {
return
}
chapters.append(Chapter(index: chapters.count, title: title,
paragraphs: body))
}

for (line, kind) in zip(lines, kinds) {
switch kind {
case.volume:
flush()
currentVolume = cleanTitle(line)
title = currentVolume ??  line
paragraphs = []
sawTitle = true
case.chapter,.special:
flush()
let own = cleanTitle(line)
// 卷分级：章标题带卷名前缀，目录里能看出层级
title = currentVolume.map { "\($0) · \(own)"} ??  own
paragraphs = []
sawTitle = true
case.body:
paragraphs.append(line)
}
}
flush()
if chapters.isEmpty { return fallbackSplit(lines)}
// 只有一章且正文很长（标题识别只命中极少）：仍按字数
// 均匀拆，避免整本一章翻不动；标题保留在第一章
if chapters.count == 1 {
let total = chapters[0].paragraphs.reduce(0) { $0 + $1.count}
if total > fallbackChapterChars * 3 {
return fallbackSplit(chapters[0].paragraphs,
firstTitle: chapters[0].title)
}
}
return chapters
}

/// 目录页抑制：连续 >=4 行标题且无正文间隔 → 判定目录区，
/// 该区行全部降为正文并合并成「目录」一章的段落（不切碎）；
/// 目录区之后的首个真标题不受影响。仅抑制出现在正文开始
/// 前或紧跟卷标题后的连续标题串（书中段连续短章标题后跟
/// 正文的正常结构每章都有正文，不会连续 4 标题）。

/// 提取「第X章/节/回/话/幕」章号（阿拉伯/中文数字），无则 nil
static func chapterNumber(_ line: String) -> Int? {
let chinese: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2,
"两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7,
"八": 8, "九": 9]
guard let start = line.firstIndex(of: "第") else { return nil }
var idx = line.index(after: start)
var digits = ""
var value = 0
var saw = false
while idx < line.endIndex {
let c = line[idx]
if c.isNumber, let d = c.wholeNumberValue {
digits += String(d); saw = true
} else if let d = chinese[c] {
value = value * 10 + d; saw = true
} else if c == "十" {
value = (value == 0 ? 1 : value) * 10; saw = true
} else if c == "百" {
value = (value == 0 ? 1 : value) * 100; saw = true
} else { break }
idx = line.index(after: idx)
}
guard saw, idx < line.endIndex,
"章节回话幕".contains(line[idx]) else { return nil }
if !digits.isEmpty { return Int(digits) }
return value
}

static func suppressTOC(lines: [String], kinds: inout [LineKind]) {
var i = 0
var sawBody = false
while i < lines.count {
if kinds[i] == .body { sawBody = true; i += 1; continue}
var j = i
while j < lines.count, kinds[j] != .body { j += 1}
let run = j - i
// 目录特征：长串标题 + （尚未见正文 或 串后正文很长
// 才出现下一标题）。中段真章节串（每章极短）也可能
// 连续，但那种书章节本就碎，抑制后并为一章更可读；
// 阈值取 4 且要求串中标题互不相同（重复标题是正文
// 呼应不是目录）才抑制。
let titles = Array(lines[i..<j])
if run >= tocRunThreshold, Set(titles).count == run, !sawBody {
// 目录串后紧跟真第一章时章号重启（第8章→第一章）：
// 只抑制重启点之前的目录区，真标题保留切章
var cut = j
var maxNumber = 0
for k in i..<j {
if let n = chapterNumber(lines[k]) {
if maxNumber > 0, n <= maxNumber { cut = k; break }
maxNumber = max(maxNumber, n)
}
}
if cut - i >= tocRunThreshold {
for k in i..<cut { kinds[k] = .body}
}
// 目录行前插入标记由调用方无法改 lines：借首行
// 仍为正文段落，章名走默认「正文」；为让目录可辨，
// 把首行改判 special 标题「目录」语义——但 lines
// 不可变，改用 kind 标记：首行.special，其余正文，
// 标题文本即原首行（多为第一章名）不理想。
// 折中：全部正文，落在前言章，目录行完整保留。
}
i = j
}
}

/// 纯数字标题噪声抑制：全文数字标题占比过高（多半是页码/
/// 编号正文）时全部降级；数字标题与真章标题并存时只保留
/// 真章标题（数字行降正文），避免双轨切碎。
static func suppressNumericNoise(lines: [String], kinds: inout [LineKind]) {
var numericIndices: [Int] = []
var realTitles = 0
for (i, line) in lines.enumerated() where kinds[i] != .body {
let stripped = line.trimmingCharacters(
in: CharacterSet(charactersIn: "《》〈〉「」『』()（）*★☆◆◇■□·—-=~# 　"))
if stripped.first?.isNumber == true,
!stripped.contains("第") {
numericIndices.append(i)
} else {
realTitles += 1
}
}
guard !numericIndices.isEmpty else { return}
let bodyCount = kinds.filter { $0 == .body}.count
if realTitles > 0 || numericIndices.count > bodyCount * 2 {
for i in numericIndices { kinds[i] = .body}
}
}

/// 无标题兜底：按段落累计字数均匀分章，章名「第N部分」，
/// 不在段落中间切。短书单章「正文」。
static func fallbackSplit(_ paragraphs: [String],
firstTitle: String? = nil) -> [Chapter] {
let total = paragraphs.reduce(0) { $0 + $1.count}
guard total > fallbackChapterChars else {
return [Chapter(index: 0, title: firstTitle ??  "正文",
paragraphs: paragraphs)]
}
let target = max(fallbackChapterChars, total / max(total / fallbackChapterChars, 1))
var chapters: [Chapter] = []
var current: [String] = []
var chars = 0
func flush() {
guard !current.isEmpty else { return}
let n = chapters.count + 1
chapters.append(Chapter(
index: chapters.count,
title: n == 1 ? (firstTitle  ??  "第1部分") : "第\(n)部分",
paragraphs: current))
current = []
chars = 0
}
for paragraph in paragraphs {
current.append(paragraph)
chars += paragraph.count
if chars >= target { flush()}
}
flush()
return chapters
}

/// 标题清理：去装饰符与多余空白，保留原文主体
static func cleanTitle(_ line: String) -> String {
var s = line.trimmingCharacters(in: .whitespaces)
let decoSet = CharacterSet(
charactersIn: "《》〈〉「」『』*★☆◆◇■□=~#")
s = s.trimmingCharacters(in: decoSet)
.trimmingCharacters(in: .whitespaces)
// 连续空白压成单空格
while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
s = s.replacingOccurrences(of: "　", with: " ")
return s.isEmpty ? line : s
}
}
