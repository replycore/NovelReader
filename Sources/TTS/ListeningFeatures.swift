import Foundation

// MARK: - 听书补全（D-79，参考爱阅记听书页逐项真实现）

/// 全屏听书屏幕常亮档：与系统一致（不干预）/常亮/不常亮
enum FullscreenKeepAwake: String, Codable, Equatable, CaseIterable {
case system, always, never
var label: String {
switch self {
case.system: return "与系统一致"
case.always: return "常亮"
case.never: return "不常亮"
}
}
/// 进入全屏时 isIdleTimerDisabled 应设的值；
/// nil = 不干预（跟随系统自动锁屏设置）
var idleTimerDisabled: Bool? {
switch self {
case.system: return nil
case.always: return true
case.never: return false
}
}
}

/// 系统控制界面（锁屏/控制中心 Now Playing）显示内容档
enum NowPlayingStyle: String, Codable, Equatable, CaseIterable {
/// 标题=书名，副标题=章名
case bookChapter
/// 标题=章名，副标题=书名
case chapterBook
/// 标题=当前句，副标题=书名·章名
case currentSentence
var label: String {
switch self {
case.bookChapter: return "书名+章名"
case.chapterBook: return "章名+书名"
case.currentSentence: return "当前句"
}
}

/// 纯逻辑组装标题/副标题（单测覆盖）
static func compose(style: NowPlayingStyle, book: String,
chapter: String, sentence: String)
-> (title: String, subtitle: String) {
let bookTitle = book.isEmpty ? "朗读" : book
switch style {
case.bookChapter:
return (bookTitle, chapter)
case.chapterBook:
return (chapter.isEmpty ? bookTitle : chapter,
chapter.isEmpty ? "" : bookTitle)
case.currentSentence:
let text = sentence.trimmingCharacters(
in:.whitespacesAndNewlines)
let subtitle = [book, chapter]
.filter {!$0.isEmpty}.joined(separator: " · ")
return (text.isEmpty ? bookTitle : text, subtitle)
}
}
}

/// 进入后台时朗读动作：不操作=跟随「后台播放」开关；
/// 暂停=进后台必暂停；继续=进后台不暂停
enum BackgroundPauseAction: String, Codable, Equatable, CaseIterable {
case none, pause, keepPlaying
var label: String {
switch self {
case.none: return "不操作"
case.pause: return "暂停朗读"
case.keepPlaying: return "继续朗读"
}
}

static func shouldPause(action: BackgroundPauseAction,
backgroundPlaybackEnabled: Bool) -> Bool {
switch action {
case.none: return !backgroundPlaybackEnabled
case.pause: return true
case.keepPlaying: return false
}
}
}

/// 仅 WiFi 在线合成判定（纯逻辑，网络状态由播放器注入）
enum WiFiOnlySynthesisPolicy {
static func shouldBlock(enabled: Bool, engine: TTSEngine,
isWiFi: Bool) -> Bool {
// 离线引擎不联网，永不拦截；已缓存音频在
// 播放器查缓存后才走此判定，缓存可播
enabled && engine != .offline && !isWiFi
}

static let blockedMessage =
"仅 WiFi 合成已开，当前不是 WiFi，已暂停在线合成（已缓存的句子可播；连上 WiFi 后点朗读重试，或在听书设置关闭此项）"
}

/// 离线语音（AVSpeechSynthesizer）参数映射（纯逻辑单测）
enum OfflineVoicePolicy {
/// 语速百分比（-50...100）→ utterance.rate
/// （AVSpeechUtterance 默认 0.5，范围 0...1）
static func rate(percent: Double) -> Float {
Float(min(max(0.5 * (1 + percent / 100), 0.1), 1.0))
}
/// 音调百分比（-50...50）→ pitchMultiplier（0.5...2）
static func pitch(percent: Double) -> Float {
Float(min(max(1 + percent / 100, 0.5), 2.0))
}
/// 音量百分比（-50...100，0=默认满）→ 0...1
static func volume(percent: Double) -> Float {
Float(min(max((100 + percent) / 100, 0), 1))
}
}

/// 自动过滤全角符号：全角字母数字转半角，全角符号
/// （＄％＆＊＠＼＾＿｀｜～￥§¶†‡•◦※☆★○●△▲□■◇◆
/// 等装饰/运算符号）删除；中文标点（，。！？；：、…—
/// 「」『』《》〈〉（）""''·）保留——它们是
/// 停顿与语义的一部分，删了会毁切句与韵律。
enum FullWidthSymbolFilter {
private static let keptPunctuation: Set<Character> = [
"，", "。", "！", "？", "；", "：", "、", "…", "—",
"「", "」", "『", "』", "《", "》", "〈", "〉",
"【", "】", "（", "）", "“", "”", "‘", "’", "·",
"～", // 波浪号常作语气延长，保留（合成引擎自处理）
]

static func apply(_ text: String) -> String {
var result = ""
result.reserveCapacity(text.count)
for character in text {
guard let scalar = character.unicodeScalars.first,
character.unicodeScalars.count == 1 else {
result.append(character)
continue
}
let value = scalar.value
switch value {
case 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
// 全角数字/字母 → 半角
if let half = Unicode.Scalar(value - 0xFEE0) {
result.append(Character(half))
}
case 0xFF01...0xFF0F, 0xFF1A...0xFF20,
0xFF3B...0xFF40, 0xFF5B...0xFF65,
0x3000...0x303F, 0xFFE0...0xFFEF:
if keptPunctuation.contains(character) {
result.append(character)
}
// 其余全角符号删除
case 0x00A7, 0x00B6, 0x2020, 0x2021, 0x2022,
0x203B, 0x25A0...0x25FF, 0x2600...0x27BF:
// §¶†‡•※ 几何/装饰符号删除
break
default:
result.append(character)
}
}
return result
}
}

/// 首页听书悬浮球（D-82）：朗读进行中（播放/合成/
/// 暂停未停）回首页也显示，复用播放器状态；试听
/// 与无书身份不显示，停止即消失
enum HomeListeningBallPolicy {
    static func visible(isActive: Bool, isPreview: Bool,
                        bookID: UUID?) -> Bool {
        isActive && !isPreview && bookID != nil
    }

    /// 点书名回书内定位当前句的续播入口：章/句取
    /// 播放器实时身份，段锚点取听书历史（同书同章
    /// 才用，防跨章旧锚点）；ReaderView 以
    /// isAutoReadLaunch 打开只定位不重播，朗读不中断
    static func resumeEntry(bookID: UUID, bookTitle: String,
                            chapterIndex: Int, chapterTitle: String,
                            sentenceIndex: Int,
                            paragraphIndex: Int? = nil,
                            history: [ListeningHistoryEntry])
        -> ListeningHistoryEntry {
        let anchor = history.first {
            $0.bookID == bookID && $0.chapterIndex == chapterIndex
        }
        return ListeningHistoryEntry(
            bookID: bookID, bookTitle: bookTitle,
            chapterIndex: max(chapterIndex, 0),
            chapterTitle: chapterTitle,
            sentenceIndex: max(sentenceIndex, 0),
            // 播放器实时段下标优先（D-150）：历史记录
            // 按句落盘但可能滞后当前句，实时值在场
            // 不用旧锚点
            paragraphIndex: paragraphIndex.flatMap {
                $0 >= 0 ? $0 : nil
            } ?? anchor?.paragraphIndex,
            sentenceExcerpt: anchor?.sentenceExcerpt ?? "")
    }
}

/// 全屏听书右上角定位（D-150）：目标章取朗读章
/// （跨章续播后与阅读章可不同），段取句计划
/// 实时段下标；标题句段 -1 落章首段。无朗读章
/// 身份返回 nil，调用方只收起全屏不乱跳。
enum FullscreenLocatePolicy {
    static func target(listeningChapter: Int?,
                       paragraphIndices: [Int],
                       sentenceIndex: Int)
        -> (chapter: Int, paragraph: Int)? {
        guard let listeningChapter, listeningChapter >= 0
        else { return nil }
        let paragraph = paragraphIndices.indices
            .contains(sentenceIndex)
            ? max(paragraphIndices[sentenceIndex], 0) : 0
        return (listeningChapter, paragraph)
    }
}

/// 首页快速朗读（D-85）：列表左滑/网格角标/长按
/// 菜单直接朗读该书。起点优先听书历史（同书、
/// 章下标有效），无历史从当前进度章首；历史章
/// 越界（书被覆盖变短）回落进度章，不播错章
enum QuickListenPolicy {
    static func startPoint(history: [ListeningHistoryEntry],
                           bookID: UUID, currentChapter: Int,
                           chapterCount: Int)
        -> (chapter: Int, sentence: Int) {
        let count = max(chapterCount, 1)
        if let entry = history.first(where: { $0.bookID == bookID }),
           entry.chapterIndex >= 0, entry.chapterIndex < count {
            return (entry.chapterIndex, max(entry.sentenceIndex, 0))
        }
        return (min(max(currentChapter, 0), count - 1), 0)
    }

    /// 网格角标形态：正在朗读该书（播放/合成中）
    /// 显示暂停，暂停中/未朗读显示播放
    static func badgeIsPause(isCurrentBook: Bool,
                             isPlayingOrSynthesizing: Bool) -> Bool {
        isCurrentBook && isPlayingOrSynthesizing
    }

    // MARK: 列表左滑两段（D-91）

    /// 第一段露出指示钮的宽度
    static let swipeRevealWidth: CGFloat = 72
    /// 松手停在露出态的最小左滑距离
    static let swipeRevealThreshold: CGFloat = 36
    /// 第二段全滑阈值：滑过才算开始朗读
    static let swipeFullThreshold: CGFloat = 180

    enum SwipeOutcome: Equatable {
        /// 回弹关闭，不朗读
        case close
        /// 停在第一段露出按钮，松手本身不朗读；
        /// 露出后点按钮朗读/暂停（D-94）
        case reveal
        /// 全滑松手，开始朗读
        case play
    }

    /// 左滑松手判定（offset 为行位移，左滑为负）。
    /// 第二段全滑松手朗读；第一段露出可点按钮
    static func swipeOutcome(offset: CGFloat) -> SwipeOutcome {
        if offset < -swipeFullThreshold { return .play }
        if offset < -swipeRevealThreshold { return .reveal }
        return .close
    }

    enum SwipeTapOutcome: Equatable {
        /// 点行进书
        case open
        /// 露出态点行只收起，不进书
        case close
        /// 点露出按钮朗读/暂停，不进书
        case play
    }

    /// 左滑行点按判定（D-94）：行内容不再是
    /// NavigationLink，点按与拖拽分开判定，
    /// 全滑松手不会误触发进书
    static func swipeRowTap(revealed: Bool) -> SwipeTapOutcome {
        revealed ? .close : .open
    }

    static func swipeButtonTap() -> SwipeTapOutcome { .play }
}
